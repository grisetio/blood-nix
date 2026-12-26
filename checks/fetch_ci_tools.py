from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import hashlib
import http.client
import io
from pathlib import Path
import sys
import tarfile
import time
import urllib.error
import urllib.request
import zipfile

ATTEMPTS = 4


class FetchError(Exception):
    pass


@dataclass(frozen=True)
class Tool:
    name: str
    version: str
    url_template: str
    sha256: str
    member_template: str | None = None

    @property
    def url(self) -> str:
        return self.url_template.format(version=self.version)

    @property
    def member(self) -> str | None:
        return self.member_template and self.member_template.format(version=self.version)


TOOLS = (
    Tool(
        name="actionlint",
        version="1.7.12",
        url_template="https://github.com/rhysd/actionlint/releases/download/v{version}/actionlint_{version}_linux_amd64.tar.gz",
        sha256="8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8",
        member_template="actionlint",
    ),
    Tool(
        name="alejandra",
        version="5.0.0",
        url_template="https://github.com/kamadorueda/alejandra/releases/download/{version}/alejandra-x86_64-unknown-linux-musl",
        sha256="9022f2fe4c1960d193cebfbc157c5d82cc8466c0f87a335eb0fc035e27fd7eb8",
    ),
    Tool(
        name="deadnix",
        version="1.3.2",
        url_template="https://conda.anaconda.org/conda-forge/linux-64/deadnix-{version}-hb17b654_0.conda",
        sha256="473e6ed2abec7cd26b010860be7c5f0653889e3f27b51f36688b47651619afe3",
        member_template="bin/deadnix",
    ),
    Tool(
        name="just",
        version="1.59.0",
        url_template="https://github.com/casey/just/releases/download/{version}/just-{version}-x86_64-unknown-linux-musl.tar.gz",
        sha256="409044617b6f06517c1035e55ca38c8c856ff8b650e41bc2aa1ef82d5903a23e",
        member_template="just",
    ),
    Tool(
        name="shellcheck",
        version="0.11.0",
        url_template="https://github.com/koalaman/shellcheck/releases/download/v{version}/shellcheck-v{version}.linux.x86_64.tar.xz",
        sha256="8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198",
        member_template="shellcheck-v{version}/shellcheck",
    ),
)


def download(url: str) -> bytes:
    for attempt in range(1, ATTEMPTS + 1):
        try:
            with urllib.request.urlopen(url, timeout=30) as response:
                return response.read()
        except (urllib.error.URLError, http.client.HTTPException, OSError) as error:
            if attempt == ATTEMPTS:
                raise FetchError(f"{url}: {error}") from error
            time.sleep(attempt)
    raise AssertionError("unreachable")


def executable(tool: Tool, content: bytes) -> bytes:
    if tool.member is None:
        return content
    if tool.url.endswith(".conda"):
        with zipfile.ZipFile(io.BytesIO(content)) as package:
            [archive_name] = [name for name in package.namelist() if name.startswith("pkg-")]
            content = package.read(archive_name)
    with tarfile.open(fileobj=io.BytesIO(content)) as archive:
        member = archive.extractfile(tool.member)
        if member is None:
            raise FetchError(f"{tool.url}: {tool.member} is not a regular file")
        return member.read()


def fetch(tool: Tool) -> bytes:
    content = download(tool.url)
    actual = hashlib.sha256(content).hexdigest()
    if actual != tool.sha256:
        raise FetchError(f"{tool.url}: expected SHA-256 {tool.sha256}, got {actual}")
    return executable(tool, content)


def install(tools: tuple[Tool, ...], destination: Path) -> None:
    with ThreadPoolExecutor(max_workers=len(tools)) as pool:
        binaries = list(pool.map(fetch, tools))
    destination.mkdir(parents=True, exist_ok=True)
    for tool, binary in zip(tools, binaries, strict=True):
        path = destination / tool.name
        path.write_bytes(binary)
        path.chmod(0o755)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Install the pinned x86_64 Linux lint tools into a directory.")
    parser.add_argument("destination", type=Path)
    try:
        install(TOOLS, parser.parse_args(argv).destination)
    except FetchError as error:
        print(f"fetch-ci-tools: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
