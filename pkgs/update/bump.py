from __future__ import annotations

import argparse
import base64
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

REPO = "anomalyco/blood"
API = "https://api.github.com"
PIN = Path("pkgs/pin.json")
ATTEMPTS = 4
RETRYABLE_STATUSES = frozenset({408, 429, 500, 502, 503, 504})
VERSION = re.compile(r"\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:\.[0-9A-Za-z]+)*)?", re.ASCII)
SHA256_HEX = re.compile(r"[0-9a-fA-F]{64}", re.ASCII)
ASSETS = {
    "aarch64-darwin": "blood-{version}-macos-arm64.tar.gz",
    "x86_64-linux": "blood-{version}-linux-x86_64.tar.gz",
    "aarch64-linux": "blood-{version}-linux-arm64.tar.gz",
}


class BumpError(Exception):
    pass


def fetch_bytes(url: str) -> bytes:
    headers = {"User-Agent": "blood-nix-update"}
    token = os.environ.get("GITHUB_TOKEN")
    if token and url.startswith(f"{API}/"):
        headers["Authorization"] = f"Bearer {token}"
    request = urllib.request.Request(url, headers=headers)
    for attempt in range(1, ATTEMPTS + 1):
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            if error.code not in RETRYABLE_STATUSES or attempt == ATTEMPTS:
                raise BumpError(f"{url}: {error}") from error
            time.sleep(attempt)
        except OSError as error:
            if attempt == ATTEMPTS:
                raise BumpError(f"{url}: {error}") from error
            time.sleep(attempt)
    raise AssertionError("unreachable")


def parse_version(text: str) -> str:
    version = text.removeprefix("v")
    if not VERSION.fullmatch(version):
        raise BumpError(f"{text!r} is not a release version such as 0.0.19 or v0.0.19")
    return version


def latest_version() -> str:
    release = json.loads(fetch_bytes(f"{API}/repos/{REPO}/releases/latest"))
    tag = release.get("tag_name") if isinstance(release, dict) else None
    if not isinstance(tag, str):
        raise BumpError("the latest GitHub release has no tag_name")
    return parse_version(tag)


def parse_checksums(payload: bytes) -> dict[str, str]:
    digests: dict[str, str] = {}
    for number, line in enumerate(payload.decode("utf-8").splitlines(), start=1):
        if not line.strip():
            continue
        digest, _, name = line.strip().partition(" ")
        name = name.strip().removeprefix("*")
        if not SHA256_HEX.fullmatch(digest) or not name:
            raise BumpError(f"SHA256SUMS.txt line {number} is not '<sha256>  <file>': {line!r}")
        if digests.setdefault(name, digest.lower()) != digest.lower():
            raise BumpError(f"SHA256SUMS.txt lists two digests for {name}")
    return digests


def hex_to_sri(digest: str) -> str:
    if not SHA256_HEX.fullmatch(digest):
        raise BumpError(f"{digest!r} is not a hex SHA-256 digest")
    return "sha256-" + base64.b64encode(bytes.fromhex(digest)).decode("ascii")


def source_sri(version: str) -> str:
    result = subprocess.run(
        [
            "nix",
            "--extra-experimental-features",
            "nix-command",
            "store",
            "prefetch-file",
            "--json",
            "--unpack",
            "--name",
            "source",
            f"https://github.com/{REPO}/archive/refs/tags/v{version}.tar.gz",
        ],
        stdout=subprocess.PIPE,
        text=True,
        check=True,
    )
    return json.loads(result.stdout)["hash"]


def build_pin(version: str, digests: dict[str, str], source_hash: str) -> dict[str, object]:
    platforms: dict[str, dict[str, str]] = {}
    for system, template in ASSETS.items():
        asset = template.format(version=version)
        if asset not in digests:
            raise BumpError(f"v{version} has no {asset} in SHA256SUMS.txt, which {system} needs")
        platforms[system] = {"asset": asset, "hash": hex_to_sri(digests[asset])}
    return {"version": version, "sourceHash": source_hash, "platforms": platforms}


def find_pin(start: Path) -> Path:
    for directory in (start, *start.parents):
        if (directory / PIN).is_file():
            return directory / PIN
    raise BumpError(f"no {PIN} here or in a parent directory; run this inside a blood-nix checkout or pass --pin")


def write_atomically(path: Path, text: str) -> None:
    with tempfile.NamedTemporaryFile("w", dir=path.parent, encoding="utf-8", delete=False) as handle:
        temporary = Path(handle.name)
        handle.write(text)
    try:
        temporary.chmod(path.stat().st_mode)
        temporary.replace(path)
    except BaseException:
        temporary.unlink()
        raise


def bump(pin_path: Path, requested: str | None) -> str:
    current = json.loads(pin_path.read_text(encoding="utf-8"))
    version = parse_version(requested) if requested else latest_version()
    digests = parse_checksums(fetch_bytes(f"https://github.com/{REPO}/releases/download/v{version}/SHA256SUMS.txt"))
    pin = build_pin(version, digests, source_sri(version))
    if pin == current:
        return f"{pin_path} already pins Blood v{version}"
    write_atomically(pin_path, json.dumps(pin, indent=2) + "\n")
    return f"{pin_path}: Blood v{current['version']} -> v{version}"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="blood-nix-update", description="Pin a Blood release in a blood-nix checkout.")
    parser.add_argument("version", nargs="?", help="release version or tag (default: the latest release)")
    parser.add_argument("--pin", type=Path, help=f"pin file to update (default: {PIN} in this checkout)")
    options = parser.parse_args(argv)
    try:
        print(bump(options.pin or find_pin(Path.cwd()), options.version))
    except (BumpError, OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        print(f"blood-nix-update: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
