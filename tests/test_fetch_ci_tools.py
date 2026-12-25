from __future__ import annotations

import contextlib
import dataclasses
import hashlib
import http.client
import io
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest import mock
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "checks"))
import fetch_ci_tools
from fetch_ci_tools import Tool

BINARY = b"#!/bin/sh\necho fixture\n"


def tar(member: str, mode: str) -> bytes:
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode=mode) as archive:
        info = tarfile.TarInfo(member)
        info.size = len(BINARY)
        archive.addfile(info, io.BytesIO(BINARY))
    return buffer.getvalue()


def conda(member: str) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as package:
        package.writestr("metadata.json", "{}")
        package.writestr("info-fixture.tar.zst", tar("info/index.json", "w:zst"))
        package.writestr("pkg-fixture.tar.zst", tar(member, "w:zst"))
    return buffer.getvalue()


def pinned(name: str, asset: str, content: bytes, member: str | None = None) -> tuple[Tool, bytes]:
    url = f"https://example.invalid/{{version}}/{asset}"
    return Tool(name, "1.2.3", url, hashlib.sha256(content).hexdigest(), member), content


FIXTURES = (
    pinned("plain", "plain", BINARY),
    pinned("gzip", "gzip.tar.gz", tar("gzip", "w:gz"), "gzip"),
    pinned("xz", "xz.tar.xz", tar("xz-v1.2.3/xz", "w:xz"), "xz-v{version}/xz"),
    pinned("conda", "conda-{version}.conda", conda("bin/conda"), "bin/conda"),
)
TOOLS = tuple(tool for tool, _ in FIXTURES)
CONTENT_BY_URL = {tool.url: content for tool, content in FIXTURES}


class FetchCiToolsTest(unittest.TestCase):
    def run_main(self, tools: tuple[Tool, ...], destination: Path) -> tuple[int, str]:
        errors = io.StringIO()
        with (
            mock.patch.object(fetch_ci_tools, "TOOLS", tools),
            mock.patch.object(fetch_ci_tools, "download", CONTENT_BY_URL.__getitem__),
            contextlib.redirect_stderr(errors),
        ):
            return fetch_ci_tools.main([str(destination)]), errors.getvalue()

    def test_installs_an_executable_from_each_archive_format(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory, "bin")
            self.assertEqual(self.run_main(TOOLS, destination), (0, ""))
            self.assertEqual({path.name for path in destination.iterdir()}, {tool.name for tool in TOOLS})
            for path in destination.iterdir():
                with self.subTest(path.name):
                    self.assertEqual(subprocess.check_output([path]), b"fixture\n")

    def test_installs_nothing_when_one_hash_is_wrong(self) -> None:
        tampered = dataclasses.replace(TOOLS[-1], sha256="0" * 64)
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory, "bin")
            status, errors = self.run_main((*TOOLS[:-1], tampered), destination)
            self.assertEqual(status, 1)
            self.assertIn(f"{tampered.url}: expected SHA-256 {'0' * 64}, got {TOOLS[-1].sha256}", errors)
            self.assertFalse(destination.exists())

    def test_reports_a_download_that_keeps_failing(self) -> None:
        with (
            mock.patch.object(fetch_ci_tools.time, "sleep"),
            mock.patch.object(fetch_ci_tools.urllib.request, "urlopen", side_effect=OSError("offline")) as urlopen,
            self.assertRaisesRegex(fetch_ci_tools.FetchError, "example.invalid: offline"),
        ):
            fetch_ci_tools.download("https://example.invalid")
        self.assertEqual(urlopen.call_count, fetch_ci_tools.ATTEMPTS)

    def test_retries_a_truncated_download(self) -> None:
        response = mock.MagicMock()
        response.__enter__.return_value.read.side_effect = [http.client.IncompleteRead(BINARY[:4], len(BINARY) - 4), BINARY]
        with (
            mock.patch.object(fetch_ci_tools.time, "sleep") as sleep,
            mock.patch.object(fetch_ci_tools.urllib.request, "urlopen", return_value=response) as urlopen,
        ):
            self.assertEqual(fetch_ci_tools.download("https://example.invalid"), BINARY)
        self.assertEqual(urlopen.call_count, 2)
        sleep.assert_called_once_with(1)

    def test_pins_match_the_tools_on_path(self) -> None:
        for tool in fetch_ci_tools.TOOLS:
            with self.subTest(tool.name):
                reported = subprocess.check_output([tool.name, "--version"], text=True)
                self.assertIn(tool.version, reported.split(), "update TOOLS in checks/fetch_ci_tools.py to match flake.lock")


if __name__ == "__main__":
    unittest.main()
