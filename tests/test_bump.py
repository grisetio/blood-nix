from __future__ import annotations

import base64
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock
import urllib.error

SCRIPT = Path(__file__).resolve().parents[1] / "pkgs/update/bump.py"
spec = importlib.util.spec_from_file_location("bump", SCRIPT)
bump = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bump)

VERSION = "1.2.3"
SOURCE_HASH = "sha256-" + base64.b64encode(b"\1" * 32).decode()
DIGESTS = {
    template.format(version=VERSION): hashlib.sha256(system.encode()).hexdigest()
    for system, template in bump.ASSETS.items()
}
CHECKSUMS = "".join(f"{digest}  {name}\n" for name, digest in DIGESTS.items()).encode()
OLD_PIN = {"version": "1.2.2", "sourceHash": "sha256-old", "platforms": {}}


class ParseVersionTest(unittest.TestCase):
    def test_accepts_versions_and_tags(self) -> None:
        for text, expected in {"0.0.19": "0.0.19", "v0.0.19": "0.0.19", "v1.0.0-rc.1": "1.0.0-rc.1"}.items():
            with self.subTest(text):
                self.assertEqual(bump.parse_version(text), expected)

    def test_rejects_anything_that_could_change_a_url(self) -> None:
        for text in ("", "latest", "1.2", "../1.2.3", "1.2.3/..", "1.2.3?x", "1.2.3\n", "vv1.2.3", "١.2.3"):
            with self.subTest(text), self.assertRaises(bump.BumpError):
                bump.parse_version(text)


class ParseChecksumsTest(unittest.TestCase):
    def test_reads_text_and_binary_mode_lines(self) -> None:
        payload = f"{'A' * 64}  text.tar.gz\n\n{'b' * 64} *binary.tar.gz\n".encode()
        self.assertEqual(bump.parse_checksums(payload), {"text.tar.gz": "a" * 64, "binary.tar.gz": "b" * 64})

    def test_rejects_malformed_lines(self) -> None:
        for line in ("<html>not found</html>", "a" * 64, f"{'a' * 63}  short.tar.gz", f"{'g' * 64}  nonhex.tar.gz"):
            with self.subTest(line), self.assertRaisesRegex(bump.BumpError, "line 1"):
                bump.parse_checksums(line.encode())

    def test_rejects_conflicting_digests(self) -> None:
        with self.assertRaisesRegex(bump.BumpError, "two digests for x"):
            bump.parse_checksums(f"{'a' * 64}  x\n{'b' * 64}  x\n".encode())


class HexToSriTest(unittest.TestCase):
    def test_matches_the_known_empty_digest(self) -> None:
        self.assertEqual(
            bump.hex_to_sri("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            "sha256-47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=",
        )

    def test_rejects_other_lengths(self) -> None:
        for digest in ("", "ab", "a" * 40, "a" * 128):
            with self.subTest(digest), self.assertRaises(bump.BumpError):
                bump.hex_to_sri(digest)


class BuildPinTest(unittest.TestCase):
    def test_pins_every_platform(self) -> None:
        pin = bump.build_pin(VERSION, DIGESTS, SOURCE_HASH)
        self.assertEqual(pin["version"], VERSION)
        self.assertEqual(pin["sourceHash"], SOURCE_HASH)
        self.assertEqual(set(pin["platforms"]), {"aarch64-darwin", "aarch64-linux", "x86_64-linux"})
        for system, platform in pin["platforms"].items():
            expected = base64.b64encode(hashlib.sha256(system.encode()).digest()).decode()
            self.assertEqual(platform["hash"], f"sha256-{expected}")

    def test_names_the_missing_asset_and_platform(self) -> None:
        digests = {name: digest for name, digest in DIGESTS.items() if "linux-arm64" not in name}
        with self.assertRaisesRegex(bump.BumpError, r"no blood-1\.2\.3-linux-arm64\.tar\.gz.*aarch64-linux"):
            bump.build_pin(VERSION, digests, SOURCE_HASH)


class SourceSriTest(unittest.TestCase):
    def test_reads_the_hash_nix_reports(self) -> None:
        result = subprocess.CompletedProcess([], 0, stdout=json.dumps({"hash": SOURCE_HASH, "storePath": "/x"}))
        with mock.patch.object(bump.subprocess, "run", return_value=result) as run:
            self.assertEqual(bump.source_sri(VERSION), SOURCE_HASH)
        command = run.call_args.args[0]
        self.assertIn("--unpack", command)
        self.assertEqual(command[-1], "https://github.com/anomalyco/blood/archive/refs/tags/v1.2.3.tar.gz")


class FetchTest(unittest.TestCase):
    def requested_headers(self, url: str) -> dict[str, str]:
        with (
            mock.patch.dict(os.environ, {"GITHUB_TOKEN": "token"}),
            mock.patch.object(bump.urllib.request, "urlopen", return_value=io.BytesIO(b"x")) as urlopen,
        ):
            self.assertEqual(bump.fetch_bytes(url), b"x")
        return dict(urlopen.call_args.args[0].header_items())

    def test_sends_the_token_to_the_api_only(self) -> None:
        self.assertEqual(self.requested_headers("https://api.github.com/x")["Authorization"], "Bearer token")
        for url in ("https://github.com/x", "https://api.github.com.example.com/x"):
            with self.subTest(url):
                self.assertNotIn("Authorization", self.requested_headers(url))

    def test_names_the_url_that_failed(self) -> None:
        url = "https://github.com/missing"
        failure = urllib.error.HTTPError(url, 404, "Not Found", None, None)
        self.addCleanup(failure.close)
        with (
            mock.patch.object(bump.urllib.request, "urlopen", side_effect=failure) as urlopen,
            mock.patch.object(bump.time, "sleep") as sleep,
            self.assertRaisesRegex(bump.BumpError, "https://github.com/missing.*404"),
        ):
            bump.fetch_bytes(url)
        self.assertEqual(urlopen.call_count, 1)
        sleep.assert_not_called()

    def test_retries_transient_http_and_network_errors(self) -> None:
        url = "https://github.com/transient"
        transient = urllib.error.HTTPError(url, 503, "Service Unavailable", None, None)
        self.addCleanup(transient.close)
        with (
            mock.patch.object(
                bump.urllib.request,
                "urlopen",
                side_effect=[transient, OSError("timed out"), io.BytesIO(b"ok")],
            ) as urlopen,
            mock.patch.object(bump.time, "sleep") as sleep,
        ):
            self.assertEqual(bump.fetch_bytes(url), b"ok")
        self.assertEqual(urlopen.call_count, 3)
        self.assertEqual(sleep.call_args_list, [mock.call(1), mock.call(2)])

    def test_stops_after_max_retry_attempts(self) -> None:
        url = "https://github.com/down"
        failures = [urllib.error.HTTPError(url, 502, "Bad Gateway", None, None) for _ in range(bump.ATTEMPTS)]
        for failure in failures:
            self.addCleanup(failure.close)
        with (
            mock.patch.object(bump.urllib.request, "urlopen", side_effect=failures) as urlopen,
            mock.patch.object(bump.time, "sleep") as sleep,
            self.assertRaisesRegex(bump.BumpError, "https://github.com/down.*502"),
        ):
            bump.fetch_bytes(url)
        self.assertEqual(urlopen.call_count, bump.ATTEMPTS)
        self.assertEqual(sleep.call_count, bump.ATTEMPTS - 1)


class CommandTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.pin = self.root / "pkgs/pin.json"
        self.pin.parent.mkdir()
        self.pin.write_text(json.dumps(OLD_PIN), encoding="utf-8")
        self.requests: list[str] = []
        self.responses = {
            "https://api.github.com/repos/anomalyco/blood/releases/latest": json.dumps({"tag_name": f"v{VERSION}"}).encode(),
            f"https://github.com/anomalyco/blood/releases/download/v{VERSION}/SHA256SUMS.txt": CHECKSUMS,
        }

    def fetch(self, url: str) -> bytes:
        self.requests.append(url)
        if url not in self.responses:
            raise bump.BumpError(f"{url}: 404")
        return self.responses[url]

    def run_command(self, *arguments: str) -> tuple[int, str, str]:
        stdout, stderr = io.StringIO(), io.StringIO()
        with (
            mock.patch.object(bump, "fetch_bytes", self.fetch),
            mock.patch.object(bump, "source_sri", return_value=SOURCE_HASH),
            contextlib.redirect_stdout(stdout),
            contextlib.redirect_stderr(stderr),
        ):
            status = bump.main(["--pin", str(self.pin), *arguments])
        return status, stdout.getvalue(), stderr.getvalue()

    def assert_unchanged(self) -> None:
        self.assertEqual(json.loads(self.pin.read_text(encoding="utf-8")), OLD_PIN)
        self.assertEqual([path.name for path in self.pin.parent.iterdir()], ["pin.json"])

    def test_pins_the_latest_release(self) -> None:
        status, output, _ = self.run_command()
        self.assertEqual(status, 0)
        self.assertIn("v1.2.2 -> v1.2.3", output)
        text = self.pin.read_text(encoding="utf-8")
        self.assertEqual(json.loads(text), bump.build_pin(VERSION, DIGESTS, SOURCE_HASH))
        self.assertEqual(text, json.dumps(json.loads(text), indent=2) + "\n")

    def test_pins_a_requested_release_without_asking_for_the_latest(self) -> None:
        self.assertEqual(self.run_command(f"v{VERSION}")[0], 0)
        self.assertFalse([url for url in self.requests if "api.github.com" in url])

    def test_leaves_a_current_pin_alone(self) -> None:
        self.run_command()
        before = self.pin.stat().st_mtime_ns
        status, output, _ = self.run_command()
        self.assertEqual(status, 0)
        self.assertIn("already pins Blood v1.2.3", output)
        self.assertEqual(self.pin.stat().st_mtime_ns, before)

    def test_reports_failures_and_keeps_the_pin(self) -> None:
        for arguments, message in ((("9.9.9",), "404"), (("nonsense",), "not a release version")):
            with self.subTest(arguments):
                status, _, errors = self.run_command(*arguments)
                self.assertEqual(status, 1)
                self.assertIn(message, errors)
                self.assert_unchanged()

    def test_rejects_a_release_without_a_tag(self) -> None:
        for payload in (b"{}", b"[]", b'{"tag_name": null}'):
            with self.subTest(payload):
                self.responses["https://api.github.com/repos/anomalyco/blood/releases/latest"] = payload
                status, _, errors = self.run_command()
                self.assertEqual(status, 1)
                self.assertIn("no tag_name", errors)
                self.assert_unchanged()

    def test_finds_the_pin_from_a_subdirectory(self) -> None:
        nested = self.root / "a/b"
        nested.mkdir(parents=True)
        self.assertEqual(bump.find_pin(nested), self.pin)

    def test_explains_a_missing_pin(self) -> None:
        with tempfile.TemporaryDirectory() as directory, self.assertRaisesRegex(bump.BumpError, "pass --pin"):
            bump.find_pin(Path(directory).resolve())


class RepositoryPinTest(unittest.TestCase):
    def test_committed_pin_matches_the_updater_format(self) -> None:
        text = (SCRIPT.parents[1] / "pin.json").read_text(encoding="utf-8")
        pin = json.loads(text)
        self.assertEqual(text, json.dumps(pin, indent=2) + "\n")
        self.assertEqual(bump.parse_version(pin["version"]), pin["version"])
        self.assertEqual(
            {system: platform["asset"] for system, platform in pin["platforms"].items()},
            {system: template.format(version=pin["version"]) for system, template in bump.ASSETS.items()},
        )


if __name__ == "__main__":
    unittest.main()
