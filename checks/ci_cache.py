from __future__ import annotations

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import hashlib
from itertools import compress
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
from typing import IO, Any

STORE_DIR = "/nix/store"
STORE_NAME = re.compile(r"[0-9a-df-np-sv-z]{32}-[0-9A-Za-z+._?=-]+")
CACHE_INFO = "StoreDir: /nix/store\nWantMassQuery: 1\nPriority: 10\n"
PATH_INFO_BATCH = 200


class CacheError(Exception):
    pass


@dataclass(frozen=True)
class PathInfo:
    name: str
    nar_hash: str
    nar_size: int
    references: tuple[str, ...]
    ca: str | None

    @property
    def digest(self) -> str:
        return digest(self.name)

    def narinfo(self) -> str:
        lines = [
            f"StorePath: {STORE_DIR}/{self.name}",
            f"URL: nar/{self.digest}.nar",
            "Compression: none",
            f"NarHash: {self.nar_hash}",
            f"NarSize: {self.nar_size}",
        ]
        if self.ca:
            lines.append(f"CA: {self.ca}")
        lines.append(f"References: {' '.join(self.references)}")
        return "\n".join(lines) + "\n"

    @classmethod
    def parse(cls, narinfo: str) -> PathInfo:
        fields = dict(line.partition(": ")[::2] for line in narinfo.splitlines())
        try:
            info = cls(
                name=store_name(fields["StorePath"]),
                nar_hash=fields["NarHash"],
                nar_size=int(fields["NarSize"]),
                references=tuple(store_name(reference) for reference in fields["References"].split()),
                ca=fields.get("CA"),
            )
        except (KeyError, ValueError) as error:
            raise CacheError(f"malformed narinfo: {error!r}") from error
        if info.narinfo() != narinfo:
            raise CacheError(f"the narinfo for {info.name} is not in the form this script writes")
        return info

    def matches(self, nar: Path) -> bool:
        status = nar.lstat()
        if not (stat.S_ISREG(status.st_mode) and 0 < status.st_size == self.nar_size):
            return False
        with nar.open("rb") as content:
            checksum = hashlib.file_digest(content, "sha256").digest()
        return self.nar_hash == f"sha256-{base64.b64encode(checksum).decode()}"


def store_name(path: str) -> str:
    name = path.removeprefix(f"{STORE_DIR}/")
    if STORE_NAME.fullmatch(name) is None:
        raise CacheError(f"expected a store path, got {path!r}")
    return name


def digest(name: str) -> str:
    return name[:32]


def run_nix(command: list[str], stdout: int | IO[bytes] = subprocess.PIPE) -> bytes:
    completed = subprocess.run(command, stdout=stdout, stderr=subprocess.PIPE)
    if completed.returncode != 0:
        errors = completed.stderr.decode("utf-8", "replace").strip()
        raise CacheError(f"{' '.join(command[:3])} exited with status {completed.returncode}: {errors}")
    return completed.stdout


def parse_derivation_outputs(document: dict[str, Any]) -> set[str]:
    return {
        store_name(output.get("path") or derivation["env"][output_name])
        for derivation in document.get("derivations", document).values()
        for output_name, output in derivation["outputs"].items()
    }


def parse_unsigned_paths(document: dict[str, Any] | list[dict[str, Any]]) -> list[PathInfo]:
    entries = document.items() if isinstance(document, dict) else [(entry["path"], entry) for entry in document]
    return [
        PathInfo(
            name=store_name(path),
            nar_hash=info["narHash"],
            nar_size=info["narSize"],
            references=tuple(store_name(reference) for reference in info["references"]),
            ca=info.get("ca"),
        )
        for path, info in entries
        if info is not None and info.get("valid", True) and not info.get("signatures")
    ]


def query_derivation_outputs(targets: list[str]) -> set[str]:
    return parse_derivation_outputs(json.loads(run_nix(["nix", "derivation", "show", "--recursive", *targets])))


def query_unsigned_paths(names: list[str]) -> list[PathInfo]:
    unsigned: list[PathInfo] = []
    for start in range(0, len(names), PATH_INFO_BATCH):
        paths = [f"{STORE_DIR}/{name}" for name in names[start : start + PATH_INFO_BATCH]]
        try:
            document = run_nix(["nix", "path-info", "--json", "--json-format", "1", *paths])
        except CacheError:
            document = run_nix(["nix", "path-info", "--json", *paths])
        unsigned.extend(parse_unsigned_paths(json.loads(document)))
    return unsigned


def nar_path(cache_dir: Path, path_digest: str) -> Path:
    return cache_dir / "nar" / f"{path_digest}.nar"


def narinfo_path(cache_dir: Path, path_digest: str) -> Path:
    return cache_dir / f"{path_digest}.narinfo"


def temporary_path(path: Path) -> Path:
    return path.with_name(f"{path.name}.tmp")


def write_atomically(path: Path, text: str) -> None:
    temporary = temporary_path(path)
    temporary.write_text(text, encoding="utf-8")
    temporary.replace(path)


def create(cache_dir: Path) -> None:
    (cache_dir / "nar").mkdir(parents=True, exist_ok=True)
    write_atomically(cache_dir / "nix-cache-info", CACHE_INFO)


def is_intact(cache_dir: Path, path_digest: str) -> bool:
    try:
        info = PathInfo.parse(narinfo_path(cache_dir, path_digest).read_bytes().decode())
        return info.digest == path_digest and info.matches(nar_path(cache_dir, path_digest))
    except (CacheError, OSError, UnicodeDecodeError):
        return False


def cached_digests(cache_dir: Path) -> set[str]:
    digests = [path.stem for path in cache_dir.glob("*.narinfo")]
    with ThreadPoolExecutor(max_workers=os.cpu_count()) as pool:
        return set(compress(digests, pool.map(lambda path_digest: is_intact(cache_dir, path_digest), digests)))


def stale_files(cache_dir: Path, kept: set[str]) -> list[Path]:
    current = {locate(cache_dir, path_digest) for path_digest in kept for locate in (nar_path, narinfo_path)}
    entries = [*cache_dir.glob("*.narinfo*"), *(cache_dir / "nar").glob("*")]
    return [path for path in entries if path not in current]


def count_entries(files: list[Path]) -> int:
    return len({path.name.partition(".")[0] for path in files})


def remove(files: list[Path]) -> None:
    for path in files:
        path.unlink()


def initialize(cache_dir: Path) -> str | None:
    create(cache_dir)
    kept = cached_digests(cache_dir)
    damaged = stale_files(cache_dir, kept)
    remove(damaged)
    return f"init kept={len(kept)} pruned={count_entries(damaged)}" if damaged else None


def add(cache_dir: Path, info: PathInfo) -> None:
    nar = nar_path(cache_dir, info.digest)
    temporary = temporary_path(nar)
    with temporary.open("wb") as output:
        run_nix(["nix-store", "--dump", f"{STORE_DIR}/{info.name}"], stdout=output)
    if not info.matches(temporary):
        size = temporary.stat().st_size
        raise CacheError(f"{STORE_DIR}/{info.name}: expected a {info.nar_size}-byte NAR with hash {info.nar_hash}, dumped {size} bytes that do not match")
    temporary.replace(nar)
    write_atomically(narinfo_path(cache_dir, info.digest), info.narinfo())


def refresh(cache_dir: Path, targets: list[str], dry_run: bool) -> str:
    closure = {digest(name): name for name in query_derivation_outputs(targets)}
    kept = cached_digests(cache_dir) & closure.keys()
    missing = sorted(closure[path_digest] for path_digest in closure.keys() - kept)
    added = query_unsigned_paths([name for name in missing if os.path.lexists(f"{STORE_DIR}/{name}")])
    stale = stale_files(cache_dir, kept)
    size = sum(nar_path(cache_dir, path_digest).stat().st_size for path_digest in kept) + sum(info.nar_size for info in added)
    if not dry_run:
        create(cache_dir)
        remove(stale)
        with ThreadPoolExecutor(max_workers=os.cpu_count()) as pool:
            list(pool.map(lambda info: add(cache_dir, info), added))
    counts = f"kept={len(kept)} added={len(added)} pruned={count_entries(stale)} total={len(kept) + len(added)}"
    return f"{'dry-run ' if dry_run else ''}{counts} size_mb={size / 1e6:.1f}"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Mirror every unsigned output in the targets' derivation closure into a file:// binary cache."
    )
    parser.add_argument("--cache-dir", type=Path, required=True)
    parser.add_argument("--targets-file", type=Path, help="read one installable per line")
    parser.add_argument("targets", nargs="*", metavar="installable")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--init", action="store_true", help="only create the cache if it is missing and remove damaged entries")
    mode.add_argument("--dry-run", action="store_true", help="report the changes without writing them")
    arguments = parser.parse_args(argv)
    try:
        if arguments.init:
            if summary := initialize(arguments.cache_dir):
                print(f"ci-cache: {summary}")
            return 0
        targets = arguments.targets
        if arguments.targets_file:
            targets += arguments.targets_file.read_text(encoding="utf-8").split()
        if not targets:
            parser.error("name at least one installable")
        print(f"ci-cache: {refresh(arguments.cache_dir, targets, arguments.dry_run)}")
    except (CacheError, OSError) as error:
        print(f"ci-cache: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
