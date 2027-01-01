from __future__ import annotations

import base64
import contextlib
from datetime import datetime, timedelta, timezone
import hashlib
import http.client
import importlib.util
import io
import json
import os
from pathlib import Path
import re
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
TAG = f"v{VERSION}"
SOURCE_HASH = "sha256-" + base64.b64encode(b"\1" * 32).decode()
DIGESTS = {bump.asset_name(system, VERSION): hashlib.sha256(system.encode()).hexdigest() for system in bump.TARGETS}
CHECKSUMS = "".join(f"{digest}  {name}\n" for name, digest in DIGESTS.items()).encode()
ATTESTED = {**DIGESTS, "SHA256SUMS.txt": hashlib.sha256(CHECKSUMS).hexdigest()}
COMMIT_BODY = b"tree 4b825dc642cb6eb9a060e54bf8d69288fbee4904\nauthor A <a@example.com> 1 +0000\ncommitter A <a@example.com> 1 +0000\n\n\xff release\n"
COMMIT = bump.commit_id(COMMIT_BODY)
DISPATCH = '/// Older than `OLDEST_CHECKOUT_PIN`.\npub const OLDEST_CHECKOUT_PIN: str = "1.2.0"\n\npriv fn f(version: str) -> bool {\n'
SEED = {"tag": "v1.2.2", "sha256": {"linux-x86_64": "a" * 64, "macos-arm64": "b" * 64, "windows-x86_64": "c" * 64}}
OLD_RELEASE = {"commit": "0" * 40, "commitObject": "", "sourceHash": "sha256-old", "platforms": {}}
OLD_PINS = {"default": "1.2.2", "oldestPin": "1.1.0", "releases": {"1.2.2": OLD_RELEASE, "1.10.0": OLD_RELEASE}}
ARCHIVE_URL = "https://example.com/native.tar.gz"
ARCHIVE_SHA256 = "a" * 64
README_PROJECT_VERSION = re.compile(r'version = "0\.1\.0";')
README_VERSION_MENTION = re.compile(
    r"(?<![0-9A-Za-z._-])v?(" + bump.VERSION.pattern + r")(?![0-9A-Za-z-]|(?:\.[0-9A-Za-z]))",
    re.ASCII,
)
SHIELDS_URL = re.compile(r"""[^\s"'()<>]*shields\.io[^\s"'()<>]*""", re.IGNORECASE)
STATIC_BADGE_SEGMENT = r"(?:[^/?-]|--)+"
STATIC_BADGE_URL = re.compile(
    rf"https://img\.shields\.io/badge/{STATIC_BADGE_SEGMENT}-{STATIC_BADGE_SEGMENT}-[0-9a-z]+\?style=flat&labelColor=090909"
)
WORKFLOW_BADGES = tuple(
    f"https://github.com/grisetio/blood-nix/actions/workflows/{workflow}/badge.svg?branch=main"
    for workflow in ("ci.yml", "verify-source.yml")
)


def archive_entry(target: str = "linux-x64", url: str = ARCHIVE_URL, sha256: str = ARCHIVE_SHA256) -> str:
    return f'Archive {{ target: "{target}", url: "{url}", sha256: "{sha256}" }}'


def package_manifest(*archives: str) -> str:
    return f'Package {{ name: "native", ffi: Ffi {{ symbols: [], archives: [{", ".join(archives)}] }} }}\n'


def release_badge(message: str) -> str:
    return f"https://img.shields.io/badge/blood-v{message}-dc1f3a?style=flat&labelColor=090909"


def non_static_badges(text: str) -> list[str]:
    return [url for url in SHIELDS_URL.findall(text) if not STATIC_BADGE_URL.fullmatch(url)]


def readme_versions(text: str) -> set[str]:
    return set(README_VERSION_MENTION.findall(README_PROJECT_VERSION.sub("", text)))


def attestation(
    repository: str = "anomalyco/blood",
    tag: str = TAG,
    commit: str = COMMIT,
    digests: dict[str, str] = ATTESTED,
) -> bytes:
    subjects = [{"uri": f"pkg:github/anomalyco/blood@{TAG}", "digest": {"sha1": commit}}]
    subjects += [{"name": name, "digest": {"sha256": digest}} for name, digest in digests.items()]
    statement = {"subject": subjects, "predicate": {"repository": repository, "tag": tag}}
    return json.dumps({"verificationResult": {"statement": statement}}).encode()


class ParseVersionTest(unittest.TestCase):
    def test_accepts_versions_and_tags(self) -> None:
        for text, expected in {"0.0.19": "0.0.19", "v0.0.19": "0.0.19", "v1.0.0-rc.1": "1.0.0-rc.1"}.items():
            with self.subTest(text):
                self.assertEqual(bump.parse_version(text), expected)

    def test_rejects_anything_that_could_change_a_url(self) -> None:
        for text in ("", "latest", "1.2", "../1.2.3", "1.2.3/..", "1.2.3?x", "1.2.3\n", "vv1.2.3", "١.2.3"):
            with self.subTest(text), self.assertRaises(bump.BumpError):
                bump.parse_version(text)


class VersionOrderTest(unittest.TestCase):
    def test_follows_semantic_versioning(self) -> None:
        ordered = ["0.0.9", "0.0.10", "1.0.0-1", "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-rc.2", "1.0.0-rc.10", "1.0.0", "1.2.0"]
        self.assertEqual(sorted(reversed(ordered), key=bump.version_order), ordered)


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


class ParseAttestationTest(unittest.TestCase):
    def test_reads_the_commit_and_asset_digests(self) -> None:
        self.assertEqual(bump.parse_attestation(attestation(), VERSION), (COMMIT, ATTESTED))

    def test_rejects_another_repository_or_tag(self) -> None:
        for payload, message in (
            (attestation(repository="attacker/blood"), "repository 'attacker/blood'"),
            (attestation(tag="v1.2.2"), "tag 'v1.2.2'"),
        ):
            with self.subTest(message), self.assertRaisesRegex(bump.BumpError, message):
                bump.parse_attestation(payload, VERSION)

    def test_requires_exactly_one_commit(self) -> None:
        document = json.loads(attestation())
        subjects = document["verificationResult"]["statement"]["subject"]
        release = subjects[0]
        for commits in (
            [],
            [release, release],
            [{**release, "uri": "pkg:github/anomalyco/blood@v1.2.2"}],
            [{**release, "digest": {"sha1": "abc123"}}],
            [{**release, "digest": {"sha1": COMMIT.upper()}}],
            [{**release, "digest": {"sha1": None}}],
        ):
            document["verificationResult"]["statement"]["subject"] = commits + subjects[1:]
            with self.subTest(commits), self.assertRaisesRegex(bump.BumpError, "does not name one commit"):
                bump.parse_attestation(json.dumps(document).encode(), VERSION)

    def test_rejects_unusable_asset_digests(self) -> None:
        for digest in ("", "a" * 40, 1):
            with self.subTest(digest), self.assertRaisesRegex(bump.BumpError, "no SHA-256 digest for x"):
                bump.parse_attestation(attestation(digests={"x": digest}), VERSION)
        document = json.loads(attestation(digests={"x": "a" * 64}))
        document["verificationResult"]["statement"]["subject"].append({"name": "x", "digest": {"sha256": "b" * 64}})
        with self.assertRaisesRegex(bump.BumpError, "two digests for x"):
            bump.parse_attestation(json.dumps(document).encode(), VERSION)

    def test_rejects_other_documents(self) -> None:
        for payload in (b"{}", b"[]", b"null", b'{"verificationResult": {"statement": {"subject": [], "predicate": {}}}}'):
            with self.subTest(payload), self.assertRaisesRegex(bump.BumpError, "unexpected shape"):
                bump.parse_attestation(payload, VERSION)


class VerifyReleaseTest(unittest.TestCase):
    def test_asks_gh_to_verify_the_release(self) -> None:
        result = subprocess.CompletedProcess([], 0, stdout=b"{}", stderr=b"")
        with mock.patch.object(bump.subprocess, "run", return_value=result) as run:
            self.assertEqual(bump.verify_release(VERSION), b"{}")
        self.assertEqual(
            run.call_args.args[0],
            ("gh", "release", "verify", "v1.2.3", "--repo", "anomalyco/blood", "--format", "json"),
        )

    def test_retries_then_reports_what_gh_said(self) -> None:
        result = subprocess.CompletedProcess([], 1, stdout=b"{}", stderr=b"no attestations for tag v1.2.3\n")
        with (
            mock.patch.object(bump.subprocess, "run", return_value=result) as run,
            mock.patch.object(bump.time, "sleep"),
            self.assertRaisesRegex(bump.BumpError, "gh release verify v1.2.3 .*no attestations for tag"),
        ):
            bump.verify_release(VERSION)
        self.assertEqual(run.call_count, bump.ATTEMPTS)


class BuildPlatformsTest(unittest.TestCase):
    def test_pins_every_platform(self) -> None:
        platforms = bump.build_platforms(VERSION, ATTESTED, DIGESTS)
        self.assertEqual(
            platforms,
            {
                "aarch64-darwin": {"asset": "blood-1.2.3-macos-arm64.tar.gz", "hash": self.sri("aarch64-darwin")},
                "x86_64-linux": {"asset": "blood-1.2.3-linux-x86_64.tar.gz", "hash": self.sri("x86_64-linux")},
                "aarch64-linux": {"asset": "blood-1.2.3-linux-arm64.tar.gz", "hash": self.sri("aarch64-linux")},
            },
        )

    def sri(self, system: str) -> str:
        return "sha256-" + base64.b64encode(hashlib.sha256(system.encode()).digest()).decode()

    def test_names_the_missing_asset_and_platform(self) -> None:
        attested = {name: digest for name, digest in ATTESTED.items() if "linux-arm64" not in name}
        with self.assertRaisesRegex(bump.BumpError, r"no attested blood-1\.2\.3-linux-arm64\.tar\.gz.*aarch64-linux"):
            bump.build_platforms(VERSION, attested, DIGESTS)

    def test_rejects_checksums_that_disagree_with_the_attestation(self) -> None:
        asset = bump.asset_name("x86_64-linux", VERSION)
        for checksums in ({**DIGESTS, asset: "f" * 64}, {name: DIGESTS[name] for name in DIGESTS if name != asset}):
            with self.subTest(checksums), self.assertRaisesRegex(bump.BumpError, f"disagree on {re.escape(asset)}"):
                bump.build_platforms(VERSION, ATTESTED, checksums)


class CommitObjectTest(unittest.TestCase):
    def test_matches_the_id_git_computes(self) -> None:
        result = subprocess.run(
            ["git", "hash-object", "-t", "commit", "--stdin"], input=COMMIT_BODY, stdout=subprocess.PIPE, check=True
        )
        self.assertEqual(result.stdout.decode().strip(), COMMIT)

    def test_encodes_the_attested_commit(self) -> None:
        self.assertEqual(base64.b64decode(bump.encode_commit_object(COMMIT_BODY, COMMIT)), COMMIT_BODY)

    def test_rejects_a_tampered_body(self) -> None:
        for body in (b"", COMMIT_BODY[:-1], COMMIT_BODY + b"\n", COMMIT_BODY.replace(b"author A", b"author B")):
            with self.subTest(body), self.assertRaisesRegex(bump.BumpError, f"not the attested commit {COMMIT}"):
                bump.encode_commit_object(body, COMMIT)

    def test_fetches_the_commit_behind_a_tag(self) -> None:
        identity = {f"GIT_{role}_{key}": "a@example.com" for role in ("AUTHOR", "COMMITTER") for key in ("NAME", "EMAIL")}
        with tempfile.TemporaryDirectory() as remote, mock.patch.dict(os.environ, identity):

            def git(*arguments: str, stdin: bytes = b"") -> str:
                command = ["git", "--git-dir", remote, "-c", "tag.gpgSign=false", *arguments]
                return subprocess.run(command, input=stdin, stdout=subprocess.PIPE, check=True).stdout.decode().strip()

            git("init", "--quiet", "--bare")
            git("config", "uploadpack.allowFilter", "true")
            tree = git("mktree")
            parent = git("commit-tree", tree, stdin=b"parent")
            commit = git("commit-tree", tree, "-p", parent, stdin=b"release")
            git("tag", "v1.2.3", commit)
            git("tag", "-a", "-m", "annotated", "v1.2.4", commit)
            with mock.patch.object(bump, "GIT_REMOTE", f"file://{remote}"):
                for version in ("1.2.3", "1.2.4"):
                    with self.subTest(version):
                        self.assertEqual(bump.commit_id(bump.read_tagged_commit(version)), commit)


class PrefetchSourceTest(unittest.TestCase):
    def test_reads_the_hash_and_path_nix_reports(self) -> None:
        result = subprocess.CompletedProcess([], 0, stdout=json.dumps({"hash": SOURCE_HASH, "storePath": "/x"}))
        with mock.patch.object(bump.subprocess, "run", return_value=result) as run:
            self.assertEqual(bump.prefetch_source(COMMIT), (SOURCE_HASH, Path("/x")))
        command = run.call_args.args[0]
        self.assertIn("--unpack", command)
        self.assertEqual(command[-1], f"https://github.com/anomalyco/blood/archive/{COMMIT}.tar.gz")


class ParseOldestPinTest(unittest.TestCase):
    def test_reads_the_constant(self) -> None:
        self.assertEqual(bump.parse_oldest_pin(DISPATCH), "1.2.0")

    def test_requires_one_definition(self) -> None:
        for text in ("", "/// `OLDEST_CHECKOUT_PIN`\n", DISPATCH * 2, DISPATCH.replace('"1.2.0"', "other()")):
            with self.subTest(text), self.assertRaisesRegex(bump.BumpError, "times instead of once"):
                bump.parse_oldest_pin(text)

    def test_rejects_a_value_that_is_not_a_version(self) -> None:
        with self.assertRaisesRegex(bump.BumpError, "not a release version"):
            bump.parse_oldest_pin(DISPATCH.replace("1.2.0", "latest"))


class SeedTest(unittest.TestCase):
    def test_reads_the_platforms_the_seed_covers(self) -> None:
        self.assertEqual(
            bump.parse_seed(json.dumps(SEED)),
            {
                "version": "1.2.2",
                "hashes": {"aarch64-darwin": bump.hex_to_sri("b" * 64), "x86_64-linux": bump.hex_to_sri("a" * 64)},
            },
        )

    def test_rejects_malformed_seeds(self) -> None:
        for seed in ([], {}, {"tag": "v1.2.2"}, {**SEED, "tag": None}, {**SEED, "sha256": {"linux-x86_64": None}}):
            with self.subTest(seed), self.assertRaisesRegex(bump.BumpError, "unexpected shape"):
                bump.parse_seed(json.dumps(seed))
        for seed, message in (
            ({**SEED, "tag": "latest"}, "not a release version"),
            ({**SEED, "sha256": {"linux-x86_64": "abc"}}, "not a hex SHA-256 digest"),
            ({**SEED, "sha256": {"windows-x86_64": "c" * 64}}, "no digest for macos-arm64"),
        ):
            with self.subTest(seed), self.assertRaisesRegex(bump.BumpError, message):
                bump.parse_seed(json.dumps(seed))

    def test_a_release_can_lack_a_seed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            self.assertIsNone(bump.read_seed(Path(directory)))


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

    def test_retries_a_truncated_response(self) -> None:
        url = "https://github.com/truncated"
        connection = mock.Mock()
        connection.makefile.return_value = io.BytesIO(b"HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\npart")
        truncated = http.client.HTTPResponse(connection)
        truncated.begin()
        with (
            mock.patch.object(bump.urllib.request, "urlopen", side_effect=[truncated, io.BytesIO(b"complete")]) as urlopen,
            mock.patch.object(bump.time, "sleep") as sleep,
        ):
            self.assertEqual(bump.fetch_bytes(url), b"complete")
        self.assertEqual(urlopen.call_count, 2)
        self.assertEqual(sleep.call_args_list, [mock.call(1)])

    def test_reports_a_response_that_stays_truncated(self) -> None:
        response = mock.MagicMock()
        response.__enter__.return_value.read.side_effect = http.client.IncompleteRead(b"part", 4)
        with (
            mock.patch.object(bump.urllib.request, "urlopen", return_value=response) as urlopen,
            mock.patch.object(bump.time, "sleep"),
            self.assertRaisesRegex(bump.BumpError, "https://github.com/truncated.*IncompleteRead"),
        ):
            bump.fetch_bytes("https://github.com/truncated")
        self.assertEqual(urlopen.call_count, bump.ATTEMPTS)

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


class PackageArchivesTest(unittest.TestCase):
    def assert_refused(self, message: str, text: str) -> None:
        with self.subTest(text), self.assertRaisesRegex(bump.BumpError, message):
            bump.parse_package_archives(text)

    def test_reads_every_spelling_of_an_ffi_field(self) -> None:
        expected = {"linux-x64": {"url": ARCHIVE_URL, "sha256": ARCHIVE_SHA256}}
        ffi = f"Ffi {{ archives: [{archive_entry()}] }}"
        for value in (ffi, f".Some {{ value: {ffi} }}"):
            with self.subTest(value):
                self.assertEqual(bump.parse_package_archives(f"Package {{ ffi: {value} }}"), expected)
        for fields in ("", "ffi: .None", "ffi: Ffi {}", 'ffi: .Some { value: Ffi { symbols: ["a"] } }', "ffi: Ffi { archives: [] }"):
            with self.subTest(fields):
                self.assertEqual(bump.parse_package_archives(f"Package {{ {fields} }}"), {})

    def test_reads_a_manifest_that_uses_the_whole_data_syntax(self) -> None:
        text = (
            "\ufeff/// Archives: [Archive { }]\nPackage {\n"
            '    name: "native"\n'
            '    deps: [Dep { name: "a", caps: [.Fs, .Net], source: .Git { url: "https://example.com/a" } }]\n'
            '    note: r#"a "quoted" // value"#\n'
            '    pattern: r"[{"\n'
            '    escaped: "\\"}\\\\"\n'
            f"    r#ffi: Ffi {{\n        r#archives: [\n            {archive_entry('windows-x64')}\n"
            f"            {archive_entry('android-arm64')},\n        ]\n        common: Link {{ count: 1 }}\n    }}\n}}\n"
        )
        self.assertEqual(list(bump.parse_package_archives(text)), ["android-arm64", "windows-x64"])

    def test_accepts_only_canonical_targets_once(self) -> None:
        for target in bump.ARCHIVE_TARGETS:
            with self.subTest(target):
                self.assertEqual(list(bump.parse_package_archives(package_manifest(archive_entry(target)))), [target])
        self.assertEqual(len(bump.ARCHIVE_TARGETS), 20)
        for target in ("", " linux-x64", "x86_64-linux", "x86_64-unknown-linux-gnu", "wasm32", "windows-x86_64", "apple"):
            self.assert_refused("not a canonical archive target", package_manifest(archive_entry(target)))
        self.assert_refused("names linux-x64 twice", package_manifest(archive_entry(), archive_entry()))

    def test_accepts_only_archive_urls_that_blood_downloads(self) -> None:
        for url in ("https://example.com/a.zip", "https://example.com:8443/a/b@1/c.tar.gz", "https://example.com/.zip"):
            with self.subTest(url):
                self.assertEqual(bump.parse_package_archives(package_manifest(archive_entry(url=url)))["linux-x64"]["url"], url)
        for url in (
            "",
            "http://example.com/a.tar.gz",
            "HTTPS://example.com/a.tar.gz",
            "https:///a.tar.gz",
            "https://example.tar.gz",
            "https://user:pass@example.com/a.tar.gz",
            "https://example.com/a.tar.gz?x=1",
            "https://example.com/a.tar.gz#x",
            "https://example.com/a.tar.xz",
            "https://example.com/a b.tar.gz",
            "https://example.com/a\x7f.tar.gz",
        ):
            self.assert_refused("is not an https:// URL", package_manifest(archive_entry(url=url)))
        for url in ("https://example.com/a\\\\b.tar.gz", "https://example.com/$name.tar.gz"):
            self.assert_refused("must be a plain string", package_manifest(archive_entry(url=url)))

    def test_accepts_only_lowercase_sha256(self) -> None:
        for sha256 in ("", "a" * 63, "a" * 65, "A" * 64, "g" * 64, "\u0661" * 64):
            self.assert_refused("64 lowercase hex digits", package_manifest(archive_entry(sha256=sha256)))

    def test_refuses_other_shapes(self) -> None:
        for message, text in (
            ("expected Package", "Workspace {}"),
            ("expected Ffi", "Package { ffi: .Other }"),
            ("expected Ffi", 'Package { ffi: "Ffi" }'),
            ("expected Ffi", "Package { ffi: .Some { value: .None } }"),
            ("expected .Some", "Package { ffi: .Some { other: Ffi {} } }"),
            ("must be a list", f"Package {{ ffi: Ffi {{ archives: {archive_entry()} }} }}"),
            ("expected Archive", "Package { ffi: Ffi { archives: [Link {}] } }"),
            ("needs exactly target, url, sha256", package_manifest('Archive { target: "linux-x64" }')),
            ("needs exactly target, url, sha256", package_manifest(archive_entry().replace(" }", ', extra: "1" }'))),
            ("must be a plain string", package_manifest("Archive { target: linux, url: [], sha256: .None }")),
            ("names ffi twice", "Package { ffi: .None, r#ffi: Ffi {} }"),
            ("end of the file", "Package { ffi: Ffi {"),
            ("expected one value", "Package {} Package {}"),
            ("cannot read", 'Package { note: """block""" }'),
            ("expected a value", "Package { ffi: , }"),
        ):
            self.assert_refused(message, text)


class NativeArchivesTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.source = Path(directory.name).resolve()

    def write(self, path: str, text: str) -> Path:
        file = self.source / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text, encoding="utf-8")
        return file

    def test_reads_each_package_that_has_archives(self) -> None:
        self.assertEqual(bump.read_native_archives(self.source), {})
        self.write("package.blood", package_manifest(archive_entry("macos-x64")))
        self.write("pkg/plain/package.blood", 'Package { name: "plain" }')
        self.write("pkg/tls/package.blood", 'Package { name: "tls" }')
        self.write("pkg/tls/native/package.blood", package_manifest(archive_entry("linux-x64"), archive_entry("linux-arm64")))
        self.write("pkg/a/package.blood", package_manifest(archive_entry()))
        found = bump.read_native_archives(self.source)
        self.assertEqual({path: list(archives) for path, archives in found.items()}, {"pkg/a": ["linux-x64"], "pkg/tls/native": ["linux-arm64", "linux-x64"]})
        self.assertEqual(list(found), ["pkg/a", "pkg/tls/native"])

    def test_names_the_manifest_it_refuses(self) -> None:
        self.write("pkg/bad/package.blood", package_manifest(archive_entry("plan9")))
        with self.assertRaisesRegex(bump.BumpError, "^pkg/bad/package.blood: 'plan9'"):
            bump.read_native_archives(self.source)

    def test_refuses_symbolic_links(self) -> None:
        outside = self.write("outside/package.blood", package_manifest(archive_entry()))
        for link, target in (
            ("pkg", outside.parent),
            ("pkg/linked", outside.parent),
            ("pkg/a/b/linked", outside.parent),
            ("pkg/a/package.blood", outside),
            ("pkg/a/package.blood", self.source / "absent"),
        ):
            with self.subTest(link=link, target=target.name):
                path = self.source / link
                path.parent.mkdir(parents=True, exist_ok=True)
                path.symlink_to(target)
                with self.assertRaisesRegex(bump.BumpError, f"^{link} is a symbolic link"):
                    bump.read_native_archives(self.source)
                path.unlink()
                for directory in sorted((self.source / "pkg").rglob("*"), reverse=True):
                    directory.rmdir()
                if (self.source / "pkg").exists():
                    (self.source / "pkg").rmdir()


class CommandTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.pin = self.root / "pkgs/releases.json"
        self.pin.parent.mkdir()
        self.pin.write_text(bump.render(OLD_PINS), encoding="utf-8")
        self.source = self.root / "source"
        for path, text in ((bump.DISPATCH, DISPATCH), (bump.SEED, json.dumps(SEED))):
            (self.source / path).parent.mkdir(parents=True)
            (self.source / path).write_text(text, encoding="utf-8")
        self.attestation = attestation()
        self.commit_body = COMMIT_BODY
        self.requests: list[str] = []
        self.responses = {
            "https://api.github.com/repos/anomalyco/blood/releases/latest": json.dumps({"tag_name": TAG}).encode(),
            f"https://github.com/anomalyco/blood/releases/download/{TAG}/SHA256SUMS.txt": CHECKSUMS,
        }
        self.release = {
            "commit": COMMIT,
            "commitObject": base64.b64encode(COMMIT_BODY).decode(),
            "sourceHash": SOURCE_HASH,
            "platforms": bump.build_platforms(VERSION, ATTESTED, DIGESTS),
            "seed": bump.parse_seed(json.dumps(SEED)),
        }

    def fetch(self, url: str) -> bytes:
        self.requests.append(url)
        if url not in self.responses:
            raise bump.BumpError(f"{url}: 404")
        return self.responses[url]

    def verify(self, version: str) -> bytes:
        if version != VERSION:
            raise bump.BumpError(f"gh release verify v{version}: release not found")
        return self.attestation

    def run_command(self, *arguments: str) -> tuple[int, str, str]:
        stdout, stderr = io.StringIO(), io.StringIO()
        with (
            mock.patch.object(bump, "fetch_bytes", self.fetch),
            mock.patch.object(bump, "verify_release", self.verify),
            mock.patch.object(bump, "read_tagged_commit", side_effect=lambda _: self.commit_body),
            mock.patch.object(bump, "prefetch_source", return_value=bump.Source(SOURCE_HASH, self.source)) as prefetch,
            contextlib.redirect_stdout(stdout),
            contextlib.redirect_stderr(stderr),
        ):
            status = bump.main(["--pin", str(self.pin), *arguments])
        for call in prefetch.call_args_list:
            self.assertEqual(call, mock.call(COMMIT))
        return status, stdout.getvalue(), stderr.getvalue()

    def pins(self) -> dict[str, object]:
        return json.loads(self.pin.read_text(encoding="utf-8"))

    def assert_refuses(self, message: str, *arguments: str) -> None:
        before = self.pin.read_bytes()
        status, _, errors = self.run_command(*arguments)
        self.assertEqual(status, 1)
        self.assertIn(message, errors)
        self.assertEqual(self.pin.read_bytes(), before)
        self.assertEqual([path.name for path in self.pin.parent.iterdir()], ["releases.json"])

    def test_makes_the_latest_release_the_default_and_keeps_the_others(self) -> None:
        status, output, _ = self.run_command()
        self.assertEqual(status, 0)
        self.assertIn("v1.2.2 -> v1.2.3", output)
        releases = {"1.2.2": OLD_RELEASE, "1.2.3": self.release, "1.10.0": OLD_RELEASE}
        self.assertEqual(self.pins(), {"default": "1.2.3", "oldestPin": "1.2.0", "releases": releases})
        self.assertEqual(self.pin.read_text(encoding="utf-8"), bump.render(self.pins()))
        self.assertEqual(list(self.pins()["releases"]), list(releases))

    def test_pins_a_requested_release_without_asking_for_the_latest(self) -> None:
        self.assertEqual(self.run_command(TAG)[0], 0)
        self.assertFalse([url for url in self.requests if "api.github.com" in url])

    def test_adds_a_release_without_changing_the_default(self) -> None:
        (self.source / bump.DISPATCH).unlink()
        status, output, _ = self.run_command("--no-default", VERSION)
        self.assertEqual(status, 0)
        self.assertIn("added Blood v1.2.3; the default stays v1.2.2", output)
        self.assertEqual(self.pins(), {**OLD_PINS, "releases": {**OLD_PINS["releases"], VERSION: self.release}})

    def test_can_make_a_pinned_release_the_default(self) -> None:
        self.run_command("--no-default", VERSION)
        added = self.pins()
        self.assertEqual(self.run_command(VERSION)[0], 0)
        self.assertEqual(self.pins(), {**added, "default": VERSION, "oldestPin": "1.2.0"})

    def test_omits_a_missing_seed(self) -> None:
        (self.source / bump.SEED).unlink()
        self.assertEqual(self.run_command()[0], 0)
        self.assertNotIn("seed", self.pins()["releases"][VERSION])

    def test_leaves_a_current_pin_alone(self) -> None:
        self.run_command()
        before = self.pin.stat().st_mtime_ns
        for arguments in ((), ("--no-default",)):
            with self.subTest(arguments):
                status, output, _ = self.run_command(*arguments)
                self.assertEqual(status, 0)
                self.assertIn("already pins Blood v1.2.3", output)
                self.assertEqual(self.pin.stat().st_mtime_ns, before)

    def test_refuses_to_change_a_pinned_release(self) -> None:
        for key, value in (("commit", "0" * 40), ("platforms", {}), ("sourceHash", "sha256-other"), ("seed", None)):
            pins = {**OLD_PINS, "releases": {**OLD_PINS["releases"], VERSION: {**self.release, key: value}}}
            self.pin.write_text(bump.render(pins), encoding="utf-8")
            for arguments in ((), (VERSION,), ("--no-default", VERSION)):
                with self.subTest(key=key, arguments=arguments):
                    self.assert_refuses(f"already pins v1.2.3 with another {key};", *arguments)

    def write_native_package(self, *archives: str) -> dict[str, object]:
        manifest = self.source / "pkg/native/package.blood"
        manifest.parent.mkdir(parents=True, exist_ok=True)
        manifest.write_text(package_manifest(*archives), encoding="utf-8")
        return bump.read_native_archives(self.source)

    def test_pins_the_native_archives_of_a_new_release(self) -> None:
        archives = self.write_native_package(archive_entry("macos-arm64"), archive_entry())
        self.assertEqual(self.run_command()[0], 0)
        self.assertEqual(self.pins()["releases"][VERSION], {**self.release, "nativeArchives": archives})
        self.assertEqual(list(archives["pkg/native"]), ["linux-x64", "macos-arm64"])
        self.assertEqual(self.pin.read_text(encoding="utf-8"), bump.render(self.pins()))

    def test_backfills_native_archives_of_a_pinned_release_once(self) -> None:
        self.assertEqual(self.run_command("--no-default", VERSION)[0], 0)
        before = self.pins()
        archives = self.write_native_package(archive_entry())
        status, output, _ = self.run_command("--no-default", VERSION)
        self.assertEqual(status, 0)
        self.assertIn("updated Blood v1.2.3; the default stays v1.2.2", output)
        releases = {**before["releases"], VERSION: {**self.release, "nativeArchives": archives}}
        self.assertEqual(self.pins(), {**before, "releases": releases})
        self.assertIn("already pins Blood v1.2.3", self.run_command("--no-default", VERSION)[1])

    def test_refuses_to_change_or_remove_pinned_native_archives(self) -> None:
        self.write_native_package(archive_entry())
        self.assertEqual(self.run_command("--no-default", VERSION)[0], 0)
        for archives in ((archive_entry(sha256="b" * 64),), (archive_entry(), archive_entry("linux-arm64")), ()):
            with self.subTest(archives):
                self.write_native_package(*archives)
                self.assert_refuses("already pins v1.2.3 with another nativeArchives;", "--no-default", VERSION)

    def test_refuses_to_backfill_native_archives_into_a_changed_release(self) -> None:
        self.write_native_package(archive_entry())
        for key, value in (("sourceHash", "sha256-other"), ("seed", None)):
            pinned = {name: entry for name, entry in {**self.release, key: value}.items() if entry is not None}
            self.pin.write_text(bump.render({**OLD_PINS, "releases": {**OLD_PINS["releases"], VERSION: pinned}}), encoding="utf-8")
            with self.subTest(key):
                self.assert_refuses(f"already pins v1.2.3 with another {key};", "--no-default", VERSION)

    def test_refuses_a_release_with_an_invalid_native_archive(self) -> None:
        manifest = self.source / "pkg/native/package.blood"
        manifest.parent.mkdir(parents=True)
        manifest.write_text(package_manifest(archive_entry("plan9")), encoding="utf-8")
        self.assert_refuses("pkg/native/package.blood: 'plan9' is not a canonical archive target")

    def test_reports_failures_and_keeps_the_pin(self) -> None:
        for arguments, message in ((("9.9.9",), "release not found"), (("nonsense",), "not a release version")):
            with self.subTest(arguments):
                self.assert_refuses(message, *arguments)

    def test_refuses_an_attestation_for_another_release(self) -> None:
        self.attestation = attestation(tag="v1.2.2")
        self.assert_refuses("is for tag 'v1.2.2'")

    def test_refuses_checksums_that_were_not_attested(self) -> None:
        self.responses[f"https://github.com/anomalyco/blood/releases/download/{TAG}/SHA256SUMS.txt"] = CHECKSUMS + b"\n"
        self.assert_refuses("SHA256SUMS.txt for v1.2.3 does not match its attested digest")

    def test_refuses_a_tag_that_moved_off_the_attested_commit(self) -> None:
        self.commit_body = COMMIT_BODY + b"moved\n"
        self.assert_refuses(f"not the attested commit {COMMIT}")

    def test_rejects_a_release_without_a_tag(self) -> None:
        for payload in (b"{}", b"[]", b'{"tag_name": null}'):
            with self.subTest(payload):
                self.responses["https://api.github.com/repos/anomalyco/blood/releases/latest"] = payload
                self.assert_refuses("no tag_name")

    def test_prints_a_plan_and_keeps_the_pin(self) -> None:
        assets = [{"name": name} for name in sorted(bump.required_assets(VERSION))]
        release = {"tag_name": TAG, "published_at": "2020-01-01T00:00:00Z", "assets": assets}
        self.responses["https://api.github.com/repos/anomalyco/blood/releases/latest"] = json.dumps(release).encode()
        self.responses["https://api.github.com/repos/anomalyco/blood/releases?per_page=100&page=1"] = json.dumps([release]).encode()
        before = self.pin.read_bytes()
        status, output, _ = self.run_command("--plan")
        self.assertEqual(status, 0)
        self.assertEqual(
            json.loads(output),
            {
                "ready": True,
                "current": "1.2.2",
                "target": VERSION,
                "missing": [],
                "promote": True,
                "overdue": [{"version": VERSION, "publishedAt": "2020-01-01T00:00:00+00:00"}],
            },
        )
        self.assertEqual(self.pin.read_bytes(), before)

    def test_plan_paginates_releases_to_find_overdue_releases_past_page_one(self) -> None:
        pinned_versions = [f"1.2.{patch}" for patch in range(102, 2, -1)]
        self.pin.write_text(
            bump.render({"default": "1.2.102", "oldestPin": "1.2.0", "releases": dict.fromkeys(pinned_versions, OLD_RELEASE)}),
            encoding="utf-8",
        )
        page_one = [PlanUpdatesTest.release(version, age=timedelta(days=5)) for version in pinned_versions]
        overdue = PlanUpdatesTest.release("1.2.1", age=timedelta(days=5))
        self.responses["https://api.github.com/repos/anomalyco/blood/releases/latest"] = json.dumps(page_one[0]).encode()
        self.responses["https://api.github.com/repos/anomalyco/blood/releases?per_page=100&page=1"] = json.dumps(page_one).encode()
        self.responses["https://api.github.com/repos/anomalyco/blood/releases?per_page=100&page=2"] = json.dumps([overdue]).encode()
        status, output, _ = self.run_command("--plan")
        self.assertEqual(status, 0)
        plan = json.loads(output)
        self.assertEqual(plan["missing"], ["1.2.1"])
        self.assertEqual([entry["version"] for entry in plan["overdue"]], ["1.2.1"])
        self.assertIn("https://api.github.com/repos/anomalyco/blood/releases?per_page=100&page=2", self.requests)

    def test_refuses_to_plan_without_changing_the_default(self) -> None:
        stderr = io.StringIO()
        with (
            mock.patch.object(bump, "fetch_bytes", self.fetch),
            contextlib.redirect_stderr(stderr),
            self.assertRaises(SystemExit) as refusal,
        ):
            bump.main(["--pin", str(self.pin), "--plan", "--no-default"])
        self.assertEqual(refusal.exception.code, 2)
        self.assertIn("--no-default cannot be used with --plan", stderr.getvalue())
        self.assertEqual(self.requests, [])

    def test_finds_the_pin_from_a_subdirectory(self) -> None:
        nested = self.root / "a/b"
        nested.mkdir(parents=True)
        self.assertEqual(bump.find_pin(nested), self.pin)

    def test_explains_a_missing_pin(self) -> None:
        with tempfile.TemporaryDirectory() as directory, self.assertRaisesRegex(bump.BumpError, "pass --pin"):
            bump.find_pin(Path(directory).resolve())

    def test_updates_readme_versions_when_promoting_default(self) -> None:
        readme = self.root / "README.md"
        readme.write_text(
            'from `v0.0.19` on\nblood_1_2_2\nbloodReleases."1.2.2"\njust bump 1.2.2\njust bump --no-default 1.2.2\n'
            f"{release_badge('1.2.2')}\n",
            encoding="utf-8",
        )
        self.assertEqual(self.run_command()[0], 0)
        self.assertEqual(
            readme.read_text(encoding="utf-8"),
            'from `v1.2.2` on\nblood_1_2_3\nbloodReleases."1.2.3"\njust bump 1.2.3\njust bump --no-default 1.2.3\n'
            f"{release_badge('1.2.3')}\n",
        )

    def test_readme_badge_follows_a_prerelease_default_and_the_release_after_it(self) -> None:
        pins = {"default": "1.2.3-rc.1", "oldestPin": "1.1.0", "releases": {"1.2.3-rc.1": OLD_RELEASE}}
        self.pin.write_text(bump.render(pins), encoding="utf-8")
        readme = self.root / "README.md"
        readme.write_text(f"{release_badge('1.2.2')}\n", encoding="utf-8")
        self.assertEqual(self.run_command("--no-default", VERSION)[0], 0)
        self.assertEqual(readme.read_text(encoding="utf-8"), f"{release_badge('1.2.3--rc.1')}\n")
        self.assertEqual(self.run_command(VERSION)[0], 0)
        self.assertEqual(readme.read_text(encoding="utf-8"), f"{release_badge('1.2.3')}\n")

    def test_leaves_readme_alone_when_no_default_keeps_default_and_earliest(self) -> None:
        readme = self.root / "README.md"
        synced = f'from `v1.2.2` on\nblood_1_2_2\nbloodReleases."1.2.2"\njust bump 1.2.2\n{release_badge("1.2.2")}\n'
        readme.write_text(synced, encoding="utf-8")
        before = readme.stat().st_mtime_ns
        self.assertEqual(self.run_command("--no-default", VERSION)[0], 0)
        self.assertEqual(readme.read_text(encoding="utf-8"), synced)
        self.assertEqual(readme.stat().st_mtime_ns, before)

    def test_repairs_drifted_readme_even_when_pin_is_already_current(self) -> None:
        self.assertEqual(self.run_command()[0], 0)
        readme = self.root / "README.md"
        for drifted in ("1.2.2", "1.2.2--rc.1", "1.2.2-rc.1"):
            with self.subTest(drifted):
                readme.write_text(
                    f'from `v1.2.2` on\nblood_1_2_2\nbloodReleases."1.2.2"\njust bump 1.2.2\n{release_badge(drifted)}\n',
                    encoding="utf-8",
                )
                self.assertEqual(self.run_command()[0], 0)
                self.assertEqual(
                    readme.read_text(encoding="utf-8"),
                    f'from `v1.2.2` on\nblood_1_2_3\nbloodReleases."1.2.3"\njust bump 1.2.3\n{release_badge("1.2.3")}\n',
                )


class RepositoryPinTest(unittest.TestCase):
    def setUp(self) -> None:
        self.text = (SCRIPT.parents[1] / "releases.json").read_text(encoding="utf-8")
        self.pins = json.loads(self.text)
        self.releases = self.pins["releases"]

    def assert_sha256(self, sri: str) -> None:
        algorithm, _, digest = sri.partition("-")
        self.assertEqual(algorithm, "sha256")
        self.assertEqual(len(base64.b64decode(digest, validate=True)), 32)

    def test_matches_the_updater_format(self) -> None:
        self.assertEqual(self.text, bump.render(self.pins))
        self.assertEqual(list(self.pins), ["default", "oldestPin", "releases"])
        self.assertEqual(list(self.releases), sorted(self.releases, key=bump.version_order))
        for version in (self.pins["oldestPin"], *self.releases):
            self.assertEqual(bump.parse_version(version), version)

    def test_the_default_is_pinned_and_not_older_than_the_oldest_pin(self) -> None:
        self.assertIn(self.pins["default"], self.releases)
        self.assertGreaterEqual(bump.version_order(self.pins["default"]), bump.version_order(self.pins["oldestPin"]))

    def test_every_commit_object_matches_its_commit(self) -> None:
        for version, release in self.releases.items():
            with self.subTest(version):
                body = base64.b64decode(release["commitObject"], validate=True)
                self.assertEqual(bump.commit_id(body), release["commit"])

    def test_every_release_pins_its_source_and_platforms(self) -> None:
        for version, release in self.releases.items():
            with self.subTest(version):
                self.assertLessEqual(set(release), {"commit", "commitObject", "sourceHash", "platforms", "seed", "nativeArchives"})
                self.assert_sha256(release["sourceHash"])
                assets = {system: platform["asset"] for system, platform in release["platforms"].items()}
                self.assertEqual(assets, {system: bump.asset_name(system, version) for system in bump.TARGETS})
                for platform in release["platforms"].values():
                    self.assert_sha256(platform["hash"])

    def test_every_native_archive_is_one_that_blood_downloads(self) -> None:
        for version, release in self.releases.items():
            if "nativeArchives" not in release:
                continue
            native_archives = release["nativeArchives"]
            self.assertTrue(native_archives)
            self.assertEqual(list(native_archives), sorted(native_archives))
            for path, archives in native_archives.items():
                self.assertTrue(archives)
                self.assertRegex(path, r"\Apkg(?:/[0-9a-z_]+)+\Z")
                self.assertEqual(list(archives), sorted(archives))
                for target, archive in archives.items():
                    with self.subTest(version=version, path=path, target=target):
                        self.assertEqual(bump.parse_package_archives(package_manifest(archive_entry(target, **archive))), {target: archive})

    def test_every_seed_matches_the_release_it_names(self) -> None:
        for version, release in self.releases.items():
            if "seed" not in release:
                continue
            seed = release["seed"]
            for system, digest in seed["hashes"].items():
                with self.subTest(version=version, system=system):
                    self.assert_sha256(digest)
                    if seed["version"] in self.releases:
                        self.assertEqual(digest, self.releases[seed["version"]]["platforms"][system]["hash"])

    def test_readme_matches_the_default_and_earliest_releases(self) -> None:
        root = SCRIPT.parents[2]
        readme = (root / "README.md").read_text(encoding="utf-8")
        default = self.pins["default"]
        earliest = next(iter(self.releases))
        for pattern in (
            bump.README_ATTRIBUTE,
            bump.README_RELEASE_KEY,
            bump.README_BUMP_COMMAND,
            bump.README_EARLIEST_RELEASE,
            bump.README_RELEASE_BADGE,
        ):
            with self.subTest(pattern=pattern.pattern):
                self.assertRegex(readme, pattern)
        self.assertEqual(readme, bump.sync_readme(readme, default, earliest))
        self.assertIn(f'src="{release_badge(bump.badge_version(default))}"', readme)
        self.assertFalse((root / "assets/blood-nix.gif").exists())
        self.assertNotIn('src="assets/', readme)
        for asset in ("blood-nix.gif", "blood-nix-wordmark-dark.svg", "blood-nix-wordmark-light.svg"):
            self.assertIn(f"https://raw.githubusercontent.com/grisetio/blood-nix/assets/{asset}", readme)
        self.assertLessEqual(readme_versions(readme), {default, earliest})

    def test_every_readme_version_follows_a_future_release(self) -> None:
        readme = (SCRIPT.parents[2] / "README.md").read_text(encoding="utf-8")
        synced = bump.sync_readme(readme, "99.0.0", "0.0.19")
        self.assertEqual(readme_versions(synced), {"0.0.19", "99.0.0"})
        self.assertEqual(set(bump.README_ATTRIBUTE.findall(synced)), {"blood_99_0_0"})
        self.assertEqual(bump.README_RELEASE_BADGE.findall(synced), ["99.0.0"])

    def test_readme_badges_are_native_or_static(self) -> None:
        readme = (SCRIPT.parents[2] / "README.md").read_text(encoding="utf-8")
        for badge in WORKFLOW_BADGES:
            with self.subTest(badge):
                self.assertIn(f'src="{badge}"', readme)
        self.assertEqual(non_static_badges(readme), [])

    def test_badge_scanner_catches_every_badge_that_is_not_static(self) -> None:
        static = f'<img src="{release_badge("1.0.0--rc.1")}">'
        self.assertEqual(non_static_badges(static), [])
        for url in (
            "https://img.shields.io/github/actions/workflow/status/grisetio/blood-nix/ci.yml?branch=main&style=flat&labelColor=090909",
            "https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fexample.com&query=%24.default&style=flat&labelColor=090909",
            "HTTPS://IMG.SHIELDS.IO/Badge/Dynamic/json?url=https%3A%2F%2Fexample.com&style=flat&labelColor=090909",
            "https://img.shields.io/endpoint?url=https%3A%2F%2Fexample.com",
            "https://img.shields.io/github/v/release/anomalyco/blood",
            "https://img.shields.io/badge/blood-v1.0.0-rc.1-dc1f3a?style=flat&labelColor=090909",
            "https://img.shields.io/badge/license-MIT-30363d?style=flat-square&labelColor=090909",
        ):
            for text in (f'{static}<img src="{url}">', f"{static}![badge]({url})"):
                with self.subTest(text):
                    self.assertEqual(non_static_badges(text), [url])

    def test_sync_readme_moves_between_releases_and_prereleases(self) -> None:
        messages = {
            "0.0.25": "0.0.25",
            "1.0.0-rc.1": "1.0.0--rc.1",
            "1.0.0-rc.12": "1.0.0--rc.12",
            "1.0.0-beta": "1.0.0--beta",
            "1.0.0": "1.0.0",
        }

        def readme(version: str) -> str:
            return (
                f'from `v0.0.19` on\nbloodReleases."{version}"\njust bump {version}\n'
                f'<img src="{release_badge(messages[version])}" alt="Pinned Blood release">\n'
                '<img src="https://img.shields.io/badge/license-MIT-30363d?style=flat&labelColor=090909">\n'
            )

        for before in messages:
            for after in messages:
                with self.subTest(before=before, after=after):
                    self.assertEqual(bump.sync_readme(readme(before), after, "0.0.19"), readme(after))

    def test_readme_version_scanner_catches_v_prefixes_and_handles_prereleases(self) -> None:
        self.assertEqual(readme_versions('Try Blood v0.0.21.\nversion = "0.1.0";\n'), {"0.0.21"})
        self.assertEqual(readme_versions("Blood 0.1.0\n"), {"0.1.0"})
        synced = bump.sync_readme(
            'from `v0.0.19` on\nblood_0_0_22\nbloodReleases."0.0.22"\njust bump 0.0.22\n',
            "1.0.0-rc.1",
            "0.0.19",
        )
        self.assertEqual(readme_versions(synced), {"1.0.0-rc.1", "0.0.19"})


class PlanUpdatesTest(unittest.TestCase):
    NOW = datetime(2026, 12, 25, 12, tzinfo=timezone.utc)

    @classmethod
    def release(
        cls,
        version: str,
        *,
        draft: bool = False,
        prerelease: bool = False,
        missing_asset: str | None = None,
        age: timedelta = timedelta(hours=1),
    ) -> dict[str, object]:
        return {
            "tag_name": f"v{version}",
            "draft": draft,
            "prerelease": prerelease,
            "published_at": None if draft else (cls.NOW - age).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "assets": [{"name": name} for name in sorted(bump.required_assets(version)) if name != missing_asset],
        }

    @staticmethod
    def pins(default: str, *others: str) -> dict[str, object]:
        return {"default": default, "oldestPin": "0.0.20", "releases": dict.fromkeys((*others, default), OLD_RELEASE)}

    def overdue(
        self,
        current: dict[str, object],
        published: list[dict[str, object]],
        *,
        requested: str | None = None,
    ) -> list[str]:
        latest = None if requested else published[0]
        return [release["version"] for release in bump.plan_updates(current, published, latest, requested, self.NOW)["overdue"]]

    def test_reconciles_missed_intermediate_releases_before_latest(self) -> None:
        published = [
            self.release("0.0.22"),
            self.release("0.0.21"),
            self.release("0.0.20"),
            self.release("0.0.19"),
            self.release("0.0.23-rc.1", prerelease=True),
            self.release("0.0.24", draft=True),
        ]
        plan = bump.plan_updates(self.pins("0.0.20"), published, published[0], None, self.NOW)
        self.assertEqual(
            plan,
            {"ready": True, "current": "0.0.20", "target": "0.0.22", "missing": ["0.0.21"], "promote": True, "overdue": []},
        )

    def test_reconciles_missed_release_even_when_latest_is_already_default(self) -> None:
        published = [self.release("0.0.22"), self.release("0.0.21"), self.release("0.0.20")]
        plan = bump.plan_updates(self.pins("0.0.22", "0.0.20"), published, published[0], None, self.NOW)
        self.assertEqual(
            plan,
            {"ready": True, "current": "0.0.22", "target": "0.0.22", "missing": ["0.0.21"], "promote": False, "overdue": []},
        )

    def test_waits_when_latest_release_assets_are_incomplete(self) -> None:
        incomplete = self.release("0.0.22", missing_asset=bump.CHECKSUMS)
        published = [incomplete, self.release("0.0.21"), self.release("0.0.20")]
        plan = bump.plan_updates(self.pins("0.0.21"), published, incomplete, None, self.NOW)
        self.assertEqual(
            plan,
            {"ready": False, "current": "0.0.21", "target": "0.0.22", "missing": [], "promote": False, "overdue": []},
        )

    def test_requested_version_limits_backfill_to_older_releases(self) -> None:
        published = [self.release("0.0.23"), self.release("0.0.22"), self.release("0.0.21"), self.release("0.0.20")]
        plan = bump.plan_updates(self.pins("0.0.20"), published, None, "v0.0.22", self.NOW)
        self.assertEqual(
            plan,
            {"ready": True, "current": "0.0.20", "target": "0.0.22", "missing": ["0.0.21"], "promote": True, "overdue": []},
        )

    def test_needs_a_requested_version_or_the_latest_release(self) -> None:
        with self.assertRaisesRegex(bump.BumpError, "needs a requested version or the latest GitHub release"):
            bump.plan_updates(self.pins("0.0.20"), [], None, None, self.NOW)

    def test_a_release_is_overdue_only_after_24_hours(self) -> None:
        day = timedelta(hours=24)
        for age, expected in ((day, []), (day + timedelta(seconds=1), ["0.0.21"])):
            with self.subTest(age=age):
                self.assertEqual(self.overdue(self.pins("0.0.20"), [self.release("0.0.21", age=age)]), expected)

    def test_a_newer_release_does_not_restart_the_clock(self) -> None:
        published = [self.release("0.0.22"), self.release("0.0.21", age=timedelta(hours=30))]
        self.assertEqual(self.overdue(self.pins("0.0.20"), published), ["0.0.21"])
        self.assertEqual(self.overdue(self.pins("0.0.20", "0.0.21"), published), ["0.0.21"])
        incomplete = self.release("0.0.22", missing_asset=bump.CHECKSUMS)
        self.assertEqual(self.overdue(self.pins("0.0.20"), [incomplete, published[1]]), ["0.0.21"])

    def test_reports_when_each_overdue_release_came_out(self) -> None:
        published = [self.release("0.0.22", age=timedelta(days=2)), self.release("0.0.21", age=timedelta(days=3))]
        self.assertEqual(
            bump.plan_updates(self.pins("0.0.20"), published, published[0], None, self.NOW)["overdue"],
            [
                {"version": "0.0.21", "publishedAt": "2026-12-22T12:00:00+00:00"},
                {"version": "0.0.22", "publishedAt": "2026-12-23T12:00:00+00:00"},
            ],
        )

    def test_nothing_is_overdue_when_the_updater_has_nothing_left_to_do(self) -> None:
        old = timedelta(days=9)
        incomplete = self.release("0.0.22", missing_asset=bump.CHECKSUMS, age=old)
        ignored = [self.release("0.0.23-rc.1", prerelease=True, age=old), self.release("0.0.19", age=old)]
        for case, current, published in (
            ("current", self.pins("0.0.21"), [self.release("0.0.21", age=old), *ignored]),
            ("incomplete assets", self.pins("0.0.21"), [incomplete, self.release("0.0.21", age=old)]),
            ("pinned but never marked latest", self.pins("0.0.21", "0.0.22"), [self.release("0.0.21", age=old), self.release("0.0.22", age=old)]),
        ):
            with self.subTest(case):
                self.assertEqual(self.overdue(current, published), [])

    def test_a_requested_rollback_is_not_overdue(self) -> None:
        old = timedelta(days=9)
        published = [self.release(version, age=old) for version in ("0.0.23", "0.0.22", "0.0.21")]
        self.assertEqual(self.overdue(self.pins("0.0.22", "0.0.21"), published, requested="0.0.21"), [])
        self.assertEqual(self.overdue(self.pins("0.0.22", "0.0.21"), published, requested="0.0.23"), ["0.0.23"])

    def test_refuses_a_release_without_a_publication_time(self) -> None:
        for published_at in (None, "", "yesterday", "2026-12-25T12:00:00"):
            release = {**self.release("0.0.21"), "published_at": published_at}
            with self.subTest(published_at), self.assertRaisesRegex(bump.BumpError, "v0.0.21 has no usable published_at"):
                self.overdue(self.pins("0.0.20"), [release])


if __name__ == "__main__":
    unittest.main()
