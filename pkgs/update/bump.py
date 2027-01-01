from __future__ import annotations

import argparse
import base64
from collections.abc import Callable
from datetime import datetime, timedelta, timezone
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from typing import Any, NamedTuple, TypeVar
import urllib.error
import urllib.request

REPO = "anomalyco/blood"
API = "https://api.github.com"
GIT_REMOTE = f"https://github.com/{REPO}.git"
PIN = Path("pkgs/releases.json")
README = Path("README.md")
CHECKSUMS = "SHA256SUMS.txt"
DISPATCH = Path("compiler/drive_core/toolchain/dispatch.blood")
SEED = Path(".github/release/seed.json")
PACKAGES = Path("pkg")
PACKAGE_MANIFEST = "package.blood"
NATIVE_ARCHIVES = "nativeArchives"
ATTEMPTS = 4
RELEASES_PER_PAGE = 100
OVERDUE_AFTER = timedelta(hours=24)
RETRYABLE_STATUSES = frozenset({408, 429, 500, 502, 503, 504})
VERSION = re.compile(r"\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:\.[0-9A-Za-z]+)*)?", re.ASCII)
README_ATTRIBUTE = re.compile(r"\bblood_\d+_\d+_\d+(?:_[0-9A-Za-z_]+)?\b", re.ASCII)
README_RELEASE_KEY = re.compile(r'(?<=bloodReleases\.")' + VERSION.pattern + r'(?=")', re.ASCII)
README_BUMP_COMMAND = re.compile(r"(just bump(?: --no-default)? )" + VERSION.pattern + r"\b", re.ASCII)
README_EARLIEST_RELEASE = re.compile(r"(from `v)" + VERSION.pattern + r"(` on)", re.ASCII)
README_RELEASE_BADGE = re.compile(r"(?<=img\.shields\.io/badge/blood-v)[0-9A-Za-z.-]+(?=-[0-9A-Za-z]+\?)", re.ASCII)
COMMIT = re.compile(r"[0-9a-f]{40}", re.ASCII)
SHA256_HEX = re.compile(r"[0-9a-fA-F]{64}", re.ASCII)
OLDEST_CHECKOUT_PIN = re.compile(r'^(?:pub |priv )?const OLDEST_CHECKOUT_PIN: str = "([^"]*)"$', re.MULTILINE)
TARGETS = {
    "aarch64-darwin": "macos-arm64",
    "x86_64-linux": "linux-x86_64",
    "aarch64-linux": "linux-arm64",
}
ARCHIVE_TARGETS = frozenset(
    {
        "macos-arm64",
        "macos-x64",
        "linux-x64",
        "linux-arm64",
        "x86_64-unknown-linux-musl",
        "aarch64-unknown-linux-musl",
        "windows-x64",
        "windows-arm64",
        "wasm32-unknown",
        "wasm32-wasi",
        "ios-arm64",
        "ios-sim-arm64",
        "maccatalyst-arm64",
        "tvos-arm64",
        "tvos-sim-arm64",
        "visionos-arm64",
        "visionos-sim-arm64",
        "watchos-arm64",
        "watchos-sim-arm64",
        "android-arm64",
    }
)
ARCHIVE_FIELDS = ("target", "url", "sha256")
ARCHIVE_URL = re.compile(r"https://[^/@\x00-\x20\x7f\\?#]+/[^\x00-\x20\x7f\\?#]*\.(?:tar\.gz|zip)")
ARCHIVE_SHA256 = re.compile(r"[0-9a-f]{64}")
PLAIN_STRING = re.compile(r'"[^"\\$\r\n]*"')
MANIFEST_GAP = re.compile(r"(?:\s|//[^\r\n]*)+")
MANIFEST_TOKEN = re.compile(r'''r"[^"]*"|r#"(?:[^"]|"(?!#))*"#|"(?!"")(?:[^"\\]|\\.)*"|[][{},:]|[^][{},:"/\s]+''', re.DOTALL)
MANIFEST_MARKS = frozenset("[]{},:")
NativeArchives = dict[str, dict[str, dict[str, str]]]
Result = TypeVar("Result")


class BumpError(Exception):
    pass


class TransientError(BumpError):
    pass


class Attestation(NamedTuple):
    commit: str
    digests: dict[str, str]


class Source(NamedTuple):
    hash: str
    path: Path


class Constructor(NamedTuple):
    tag: str
    fields: dict[str, Any]


class ManifestReader:
    def __init__(self, text: str) -> None:
        self._tokens = self._tokenize(text.removeprefix("\ufeff"))
        self._position = 0

    @staticmethod
    def _tokenize(text: str) -> list[str]:
        tokens: list[str] = []
        position = 0
        while position < len(text):
            gap = MANIFEST_GAP.match(text, position)
            if gap:
                position = gap.end()
                continue
            token = MANIFEST_TOKEN.match(text, position)
            if not token:
                raise BumpError(f"cannot read {text[position : position + 20]!r}")
            tokens.append(token.group())
            position = token.end()
        return tokens

    def _peek(self) -> str:
        return self._tokens[self._position] if self._position < len(self._tokens) else ""

    def _take(self, expected: str = "") -> str:
        token = self._peek()
        if not token or (expected and token != expected):
            raise BumpError(f"expected {expected or 'a value'}, not {token or 'the end of the file'}")
        self._position += 1
        return token

    def _items(self, closer: str, read_item: Callable[[], None]) -> None:
        while self._peek() != closer:
            read_item()
            if self._peek() == ",":
                self._take()
        self._take(closer)

    def _value(self) -> Any:
        token = self._take()
        if token == "[":
            values: list[Any] = []
            self._items("]", lambda: values.append(self._value()))
            return values
        if token in MANIFEST_MARKS:
            raise BumpError(f"expected a value, not {token}")
        if token.endswith('"') or token.endswith('"#') or self._peek() != "{":
            return token
        self._take("{")
        fields: dict[str, Any] = {}

        def read_field() -> None:
            name = self._take().removeprefix("r#")
            self._take(":")
            if name in fields:
                raise BumpError(f"{token} names {name} twice")
            fields[name] = self._value()

        self._items("}", read_field)
        return Constructor(token.removeprefix(".").removeprefix("r#"), fields)

    def package(self) -> Constructor:
        value = self._value()
        if self._position != len(self._tokens):
            raise BumpError(f"expected one value in the file, not {self._peek()} after it")
        return expect_constructor(value, "Package")


def expect_constructor(value: Any, tag: str) -> Constructor:
    if not isinstance(value, Constructor) or value.tag != tag:
        raise BumpError(f"expected {tag} {{ .. }}")
    return value


def with_retries(operation: Callable[[], Result]) -> Result:
    for attempt in range(1, ATTEMPTS):
        try:
            return operation()
        except TransientError:
            time.sleep(attempt)
    return operation()


def run(*command: str) -> bytes:
    result = subprocess.run(command, capture_output=True)
    if result.returncode != 0:
        detail = result.stderr.decode("utf-8", "replace").strip() or f"exit status {result.returncode}"
        raise TransientError(f"{' '.join(command)}: {detail}")
    return result.stdout


def fetch_bytes(url: str) -> bytes:
    headers = {"User-Agent": "blood-nix-update"}
    token = os.environ.get("GITHUB_TOKEN")
    if token and url.startswith(f"{API}/"):
        headers["Authorization"] = f"Bearer {token}"
    request = urllib.request.Request(url, headers=headers)

    def attempt() -> bytes:
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            failure = TransientError if error.code in RETRYABLE_STATUSES else BumpError
            raise failure(f"{url}: {error}") from error
        except (urllib.error.URLError, http.client.HTTPException, OSError) as error:
            raise TransientError(f"{url}: {error}") from error

    return with_retries(attempt)


def parse_version(text: str) -> str:
    version = text.removeprefix("v")
    if not VERSION.fullmatch(version):
        raise BumpError(f"{text!r} is not a release version such as 0.0.19 or v0.0.19")
    return version


def version_order(version: str) -> tuple[Any, ...]:
    core, _, prerelease = version.partition("-")
    numbers = tuple(int(part) for part in core.split("."))
    if not prerelease:
        return numbers, ((2,),)
    return numbers, tuple((0, int(part)) if part.isdigit() else (1, part) for part in prerelease.split("."))


def asset_name(system: str, version: str) -> str:
    return f"blood-{version}-{TARGETS[system]}.tar.gz"


def required_assets(version: str) -> set[str]:
    return {CHECKSUMS, *(asset_name(system, version) for system in TARGETS)}


def has_required_assets(release: dict[str, Any], version: str) -> bool:
    assets = release.get("assets")
    if not isinstance(assets, list):
        return False
    names = {asset.get("name") for asset in assets if isinstance(asset, dict)}
    return required_assets(version).issubset(names)


def latest_release_payload() -> dict[str, Any]:
    release = json.loads(fetch_bytes(f"{API}/repos/{REPO}/releases/latest"))
    if not isinstance(release, dict) or not isinstance(release.get("tag_name"), str):
        raise BumpError("the latest GitHub release has no tag_name")
    return release


def latest_version() -> str:
    return parse_version(latest_release_payload()["tag_name"])


def published_releases_payload() -> list[dict[str, Any]]:
    releases: list[dict[str, Any]] = []
    page = 1
    while True:
        payload = json.loads(fetch_bytes(f"{API}/repos/{REPO}/releases?per_page={RELEASES_PER_PAGE}&page={page}"))
        if not isinstance(payload, list):
            raise BumpError("the GitHub releases response is not a list")
        releases.extend(entry for entry in payload if isinstance(entry, dict))
        if len(payload) < RELEASES_PER_PAGE:
            return releases
        page += 1


def publication_time(release: dict[str, Any]) -> datetime:
    published_at = release.get("published_at")
    try:
        return datetime.strptime(published_at, "%Y-%m-%dT%H:%M:%S%z")
    except (TypeError, ValueError) as error:
        raise BumpError(f"the GitHub release {release.get('tag_name')} has no usable published_at: {published_at!r}") from error


def eligible_releases(published: list[dict[str, Any]]) -> dict[str, datetime]:
    eligible: dict[str, datetime] = {}
    for entry in published:
        if entry.get("draft") or entry.get("prerelease"):
            continue
        tag = entry.get("tag_name")
        if not isinstance(tag, str):
            continue
        version = tag.removeprefix("v")
        if VERSION.fullmatch(version) and has_required_assets(entry, version):
            eligible[version] = publication_time(entry)
    return eligible


def plan_updates(
    current: dict[str, Any],
    published: list[dict[str, Any]],
    latest: dict[str, Any] | None,
    requested: str | None,
    now: datetime,
) -> dict[str, object]:
    if requested is not None:
        target = parse_version(requested)
        ready = True
    elif latest is None:
        raise BumpError("a plan needs a requested version or the latest GitHub release")
    else:
        target = parse_version(latest["tag_name"])
        ready = has_required_assets(latest, target)
    floor = version_order(current["oldestPin"])
    default_key = version_order(current["default"])
    target_key = version_order(target)
    eligible = eligible_releases(published)
    unpinned = {
        version
        for version in eligible
        if version not in current["releases"]
        and version_order(version) >= floor
        and (requested is None or version_order(version) <= target_key)
    }
    newer_than_default = {version for version in eligible if default_key < version_order(version) <= target_key}
    return {
        "ready": ready,
        "current": current["default"],
        "target": target,
        "missing": sorted(unpinned - {target}, key=version_order) if ready else [],
        "promote": ready and target != current["default"],
        "overdue": [
            {"version": version, "publishedAt": eligible[version].isoformat()}
            for version in sorted(unpinned | newer_than_default, key=version_order)
            if now - eligible[version] > OVERDUE_AFTER
        ],
    }


def parse_checksums(payload: bytes) -> dict[str, str]:
    digests: dict[str, str] = {}
    for number, line in enumerate(payload.decode("utf-8").splitlines(), start=1):
        if not line.strip():
            continue
        digest, _, name = line.strip().partition(" ")
        name = name.strip().removeprefix("*")
        if not SHA256_HEX.fullmatch(digest) or not name:
            raise BumpError(f"{CHECKSUMS} line {number} is not '<sha256>  <file>': {line!r}")
        if digests.setdefault(name, digest.lower()) != digest.lower():
            raise BumpError(f"{CHECKSUMS} lists two digests for {name}")
    return digests


def hex_to_sri(digest: str) -> str:
    if not SHA256_HEX.fullmatch(digest):
        raise BumpError(f"{digest!r} is not a hex SHA-256 digest")
    return "sha256-" + base64.b64encode(bytes.fromhex(digest)).decode("ascii")


def verify_release(version: str) -> bytes:
    return with_retries(lambda: run("gh", "release", "verify", f"v{version}", "--repo", REPO, "--format", "json"))


def parse_attestation(payload: bytes, version: str) -> Attestation:
    tag = f"v{version}"
    release = f"pkg:github/{REPO}@{tag}"
    try:
        statement = json.loads(payload)["verificationResult"]["statement"]
        predicate = statement["predicate"]
        if predicate["repository"] != REPO:
            raise BumpError(f"the attestation for {tag} is for repository {predicate['repository']!r}, not {REPO}")
        if predicate["tag"] != tag:
            raise BumpError(f"the attestation for {tag} is for tag {predicate['tag']!r}")
        commits = [subject["digest"]["sha1"] for subject in statement["subject"] if subject.get("uri") == release]
        assets = [(subject["name"], subject["digest"]["sha256"]) for subject in statement["subject"] if "name" in subject]
    except (AttributeError, KeyError, TypeError) as error:
        raise BumpError(f"the attestation for {tag} has an unexpected shape: {error!r}") from error
    if len(commits) != 1 or not isinstance(commits[0], str) or not COMMIT.fullmatch(commits[0]):
        raise BumpError(f"the attestation for {tag} does not name one commit for {release}: {commits}")
    digests: dict[str, str] = {}
    for name, digest in assets:
        if not isinstance(digest, str) or not SHA256_HEX.fullmatch(digest):
            raise BumpError(f"the attestation for {tag} has no SHA-256 digest for {name}: {digest!r}")
        if digests.setdefault(name, digest.lower()) != digest.lower():
            raise BumpError(f"the attestation for {tag} lists two digests for {name}")
    return Attestation(commits[0], digests)


def fetch_checksums(version: str, attested: dict[str, str]) -> dict[str, str]:
    payload = fetch_bytes(f"https://github.com/{REPO}/releases/download/v{version}/{CHECKSUMS}")
    if hashlib.sha256(payload).hexdigest() != attested.get(CHECKSUMS):
        raise BumpError(f"{CHECKSUMS} for v{version} does not match its attested digest")
    return parse_checksums(payload)


def build_platforms(version: str, attested: dict[str, str], checksums: dict[str, str]) -> dict[str, dict[str, str]]:
    platforms: dict[str, dict[str, str]] = {}
    for system in TARGETS:
        asset = asset_name(system, version)
        if asset not in attested:
            raise BumpError(f"v{version} has no attested {asset}, which {system} needs")
        if checksums.get(asset) != attested[asset]:
            raise BumpError(f"{CHECKSUMS} and the attestation for v{version} disagree on {asset}")
        platforms[system] = {"asset": asset, "hash": hex_to_sri(attested[asset])}
    return platforms


def read_tagged_commit(version: str) -> bytes:
    with tempfile.TemporaryDirectory() as directory:
        git = ("git", "--git-dir", directory)
        run(*git, "init", "--quiet", "--bare")
        fetch = (*git, "fetch", "--quiet", "--depth=1", "--no-tags", "--filter=tree:0", GIT_REMOTE)
        with_retries(lambda: run(*fetch, f"refs/tags/v{version}"))
        return run(*git, "cat-file", "commit", "FETCH_HEAD^{commit}")


def commit_id(body: bytes) -> str:
    return hashlib.sha1(b"commit " + str(len(body)).encode() + b"\0" + body).hexdigest()


def encode_commit_object(body: bytes, commit: str) -> str:
    if commit_id(body) != commit:
        raise BumpError(f"the fetched commit object hashes to {commit_id(body)}, not the attested commit {commit}")
    return base64.b64encode(body).decode("ascii")


def prefetch_source(commit: str) -> Source:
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
            f"https://github.com/{REPO}/archive/{commit}.tar.gz",
        ],
        stdout=subprocess.PIPE,
        text=True,
        check=True,
    )
    prefetched = json.loads(result.stdout)
    return Source(prefetched["hash"], Path(prefetched["storePath"]))


def parse_oldest_pin(text: str) -> str:
    pins = OLDEST_CHECKOUT_PIN.findall(text)
    if len(pins) != 1:
        raise BumpError(f"{DISPATCH} defines OLDEST_CHECKOUT_PIN {len(pins)} times instead of once")
    return parse_version(pins[0])


def parse_seed(text: str) -> dict[str, object]:
    try:
        seed = json.loads(text)
        version = parse_version(seed["tag"])
        digests = {system: seed["sha256"][target] for system, target in TARGETS.items() if target in seed["sha256"]}
        hashes = {system: hex_to_sri(digest) for system, digest in digests.items()}
    except (AttributeError, KeyError, TypeError) as error:
        raise BumpError(f"{SEED} has an unexpected shape: {error!r}") from error
    if not hashes:
        raise BumpError(f"{SEED} has no digest for {', '.join(TARGETS.values())}")
    return {"version": version, "hashes": hashes}


def read_seed(source: Path) -> dict[str, object] | None:
    path = source / SEED
    return parse_seed(path.read_text(encoding="utf-8")) if path.is_file() else None


def parse_archive(value: Any) -> tuple[str, dict[str, str]]:
    fields = expect_constructor(value, "Archive").fields
    if set(fields) != set(ARCHIVE_FIELDS):
        raise BumpError(f"an Archive needs exactly {', '.join(ARCHIVE_FIELDS)}, not {', '.join(fields) or 'no fields'}")
    for name, literal in fields.items():
        if not isinstance(literal, str) or not PLAIN_STRING.fullmatch(literal):
            raise BumpError(f"the {name} of an Archive must be a plain string")
    target, url, sha256 = (fields[name][1:-1] for name in ARCHIVE_FIELDS)
    if target not in ARCHIVE_TARGETS:
        raise BumpError(f"{target!r} is not a canonical archive target")
    if not ARCHIVE_URL.fullmatch(url):
        raise BumpError(f"{url!r} is not an https:// URL of a .tar.gz or .zip archive")
    if not ARCHIVE_SHA256.fullmatch(sha256):
        raise BumpError(f"{sha256!r} is not 64 lowercase hex digits")
    return target, {"url": url, "sha256": sha256}


def parse_package_archives(text: str) -> dict[str, dict[str, str]]:
    ffi = ManifestReader(text).package().fields.get("ffi", ".None")
    if ffi == ".None":
        return {}
    if isinstance(ffi, Constructor) and ffi.tag == "Some":
        if set(ffi.fields) != {"value"}:
            raise BumpError("expected .Some { value: Ffi { .. } }")
        ffi = ffi.fields["value"]
    values = expect_constructor(ffi, "Ffi").fields.get("archives", [])
    if not isinstance(values, list):
        raise BumpError("archives must be a list of Archive { target, url, sha256 }")
    archives: dict[str, dict[str, str]] = {}
    for value in values:
        target, archive = parse_archive(value)
        if target in archives:
            raise BumpError(f"archives names {target} twice")
        archives[target] = archive
    return dict(sorted(archives.items()))


def find_package_manifests(source: Path) -> list[Path]:
    root = source / PACKAGES
    if root.is_symlink():
        raise BumpError(f"{PACKAGES} is a symbolic link")
    if not root.is_dir():
        return []

    def refuse(error: OSError) -> None:
        raise error

    manifests: list[Path] = []
    for directory, names, files in os.walk(root, onerror=refuse):
        manifest = Path(directory, PACKAGE_MANIFEST)
        for path in (*(Path(directory, name) for name in names), manifest):
            if path.is_symlink():
                raise BumpError(f"{path.relative_to(source)} is a symbolic link")
        if PACKAGE_MANIFEST in files:
            manifests.append(manifest)
    return sorted(manifests)


def read_native_archives(source: Path) -> NativeArchives:
    found: NativeArchives = {}
    for manifest in find_package_manifests(source):
        relative = manifest.relative_to(source)
        try:
            archives = parse_package_archives(manifest.read_text(encoding="utf-8"))
        except BumpError as error:
            raise BumpError(f"{relative}: {error}") from error
        if archives:
            found[relative.parent.as_posix()] = archives
    return dict(sorted(found.items()))


def changed_keys(pinned: dict[str, Any], release: dict[str, Any]) -> list[str]:
    backfilled = {NATIVE_ARCHIVES} - pinned.keys()
    return sorted(key for key in (pinned.keys() | release.keys()) - backfilled if pinned.get(key) != release.get(key))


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


def render(pins: dict[str, object]) -> str:
    return json.dumps(pins, indent=2) + "\n"


def attribute_name(version: str) -> str:
    return "blood_" + version.replace(".", "_").replace("-", "_")


def badge_version(version: str) -> str:
    return version.replace("-", "--")


def sync_readme(text: str, default: str, earliest: str) -> str:
    synced = README_ATTRIBUTE.sub(attribute_name(default), text)
    synced = README_RELEASE_KEY.sub(default, synced)
    synced = README_BUMP_COMMAND.sub(rf"\g<1>{default}", synced)
    synced = README_RELEASE_BADGE.sub(badge_version(default), synced)
    return README_EARLIEST_RELEASE.sub(rf"\g<1>{earliest}\g<2>", synced)


def readme_for_pin(pin_path: Path) -> Path | None:
    if pin_path.name == PIN.name and pin_path.parent.name == PIN.parent.name:
        candidate = pin_path.parent.parent / README
        if candidate.is_file():
            return candidate
    return None


def bump(pin_path: Path, requested: str | None, *, set_default: bool) -> str:
    text = pin_path.read_text(encoding="utf-8")
    current = json.loads(text)
    version = parse_version(requested) if requested else latest_version()

    attestation = parse_attestation(verify_release(version), version)
    platforms = build_platforms(version, attestation.digests, fetch_checksums(version, attestation.digests))
    commit_object = encode_commit_object(read_tagged_commit(version), attestation.commit)
    source = prefetch_source(attestation.commit)
    release: dict[str, object] = {
        "commit": attestation.commit,
        "commitObject": commit_object,
        "sourceHash": source.hash,
        "platforms": platforms,
    }
    seed = read_seed(source.path)
    if seed is not None:
        release["seed"] = seed
    native_archives = read_native_archives(source.path)
    if native_archives:
        release[NATIVE_ARCHIVES] = native_archives

    changed = changed_keys(current["releases"].get(version, release), release)
    if changed:
        raise BumpError(f"{pin_path} already pins v{version} with another {', '.join(changed)}; a published release must not change")

    releases = {**current["releases"], version: release}
    updated = {
        "default": current["default"],
        "oldestPin": current["oldestPin"],
        "releases": {key: releases[key] for key in sorted(releases, key=version_order)},
    }
    if set_default:
        updated["default"] = version
        updated["oldestPin"] = parse_oldest_pin((source.path / DISPATCH).read_text(encoding="utf-8"))
    changes: dict[Path, str] = {}
    rendered = render(updated)
    if rendered != text:
        changes[pin_path] = rendered
    readme_path = readme_for_pin(pin_path)
    if readme_path is not None:
        readme = readme_path.read_text(encoding="utf-8")
        synced = sync_readme(readme, updated["default"], next(iter(updated["releases"])))
        if synced != readme:
            changes[readme_path] = synced
    if not changes:
        return f"{pin_path} already pins Blood v{version}"
    for path, contents in changes.items():
        write_atomically(path, contents)
    if set_default:
        return f"{pin_path}: Blood v{current['default']} -> v{version}"
    if version in current["releases"]:
        return f"{pin_path}: updated Blood v{version}; the default stays v{current['default']}"
    return f"{pin_path}: added Blood v{version}; the default stays v{current['default']}"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="blood-nix-update", description="Pin a Blood release in a blood-nix checkout.")
    parser.add_argument("version", nargs="?", help="release version or tag (default: the latest release)")
    parser.add_argument("--no-default", action="store_true", help="add the release without making it the default")
    parser.add_argument("--plan", action="store_true", help="print the pending update plan as JSON without modifying files")
    parser.add_argument("--pin", type=Path, help=f"pin file to update (default: {PIN} in this checkout)")
    options = parser.parse_args(argv)
    if options.plan and options.no_default:
        parser.error("--no-default cannot be used with --plan")
    try:
        pin_path = options.pin or find_pin(Path.cwd())
        if options.plan:
            current = json.loads(pin_path.read_text(encoding="utf-8"))
            latest = None if options.version else latest_release_payload()
            published = published_releases_payload()
            print(json.dumps(plan_updates(current, published, latest, options.version, datetime.now(timezone.utc))))
        else:
            print(bump(pin_path, options.version, set_default=not options.no_default))
    except (BumpError, OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        print(f"blood-nix-update: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
