from __future__ import annotations

import argparse
from collections.abc import Callable, Iterator
import contextlib
import hashlib
import os
from pathlib import Path
import re
import shutil
import stat
import sys
import tarfile
import tempfile
from typing import BinaryIO, NamedTuple
import zipfile
import zlib

MAX_ARCHIVE_BYTES = 512 * 1024 * 1024
RECEIPT = ".archive-sha256"
PAYLOAD_DIRECTORIES = ("include", "lib")
SHA256 = re.compile(r"[0-9a-f]{64}")
CONTROL_CHARACTER = re.compile(r"[\x00-\x1f\x7f]")
DRIVE_PREFIX = re.compile(r"[A-Za-z]:")
TAR_FILE_TYPES = frozenset({tarfile.REGTYPE, tarfile.AREGTYPE, tarfile.GNUTYPE_SPARSE})
FORBIDDEN_FILE_BITS = stat.S_ISUID | stat.S_ISGID | stat.S_ISVTX
FORBIDDEN_DIRECTORY_BITS = stat.S_ISUID | stat.S_ISVTX
EXECUTABLE_BITS = stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH
ENCRYPTED_FLAG = 0x1
Parts = tuple[str, ...]


class ArchiveError(Exception):
    pass


class Member(NamedTuple):
    name: str
    is_directory: bool
    mode: int
    open: Callable[[], BinaryIO]


class Layout(NamedTuple):
    directories: set[Parts]
    files: dict[Parts, Member]


def safe_parts(name: str) -> Parts:
    try:
        name.encode("utf-8")
    except UnicodeEncodeError as error:
        raise ArchiveError(f"member name {name!r} is not UTF-8") from error
    segments = name.split("/")
    if (
        not name
        or name.startswith("/")
        or "\\" in name
        or ".." in segments
        or DRIVE_PREFIX.match(name)
        or CONTROL_CHARACTER.search(name)
    ):
        raise ArchiveError(f"unsafe member path {name!r}")
    return tuple(segment for segment in segments if segment not in ("", "."))


@contextlib.contextmanager
def tar_members(source: BinaryIO) -> Iterator[list[Member]]:
    with tarfile.open(fileobj=source, mode="r:gz", encoding="utf-8", errors="surrogateescape") as archive:
        entries = archive.getmembers()
        archive.fileobj.seek(archive.offset)
        if any(archive.fileobj.read(tarfile.BLOCKSIZE)):
            raise ArchiveError("a member header is corrupt")
        for entry in entries:
            if not entry.isdir() and entry.type not in TAR_FILE_TYPES:
                raise ArchiveError(f"{entry.name!r} is not a regular file or a directory")
        yield [Member(entry.name, entry.isdir(), entry.mode, lambda entry=entry: archive.extractfile(entry)) for entry in entries]


@contextlib.contextmanager
def zip_members(source: BinaryIO) -> Iterator[list[Member]]:
    with zipfile.ZipFile(source, metadata_encoding="utf-8") as archive:
        members: list[Member] = []
        for entry in archive.infolist():
            if entry.filename != entry.orig_filename:
                raise ArchiveError(f"unsafe member path {entry.orig_filename!r}")
            mode = entry.external_attr >> 16
            expected_type = stat.S_IFDIR if entry.is_dir() else stat.S_IFREG
            if stat.S_IFMT(mode) not in (0, expected_type):
                raise ArchiveError(f"{entry.filename!r} is not a regular file or a directory")
            if entry.flag_bits & ENCRYPTED_FLAG:
                raise ArchiveError(f"{entry.filename!r} is encrypted")
            members.append(Member(entry.filename, entry.is_dir(), mode, lambda entry=entry: archive.open(entry)))
        yield members


def plan_layout(members: list[Member]) -> Layout:
    layout = Layout({()}, {})
    for member in members:
        parts = safe_parts(member.name)
        if member.mode & (FORBIDDEN_DIRECTORY_BITS if member.is_directory else FORBIDDEN_FILE_BITS):
            raise ArchiveError(f"{member.name!r} has special mode bits")
        if member.is_directory:
            layout.directories.add(parts)
        else:
            layout.files[parts] = member
        layout.directories.update(parts[:length] for length in range(len(parts)))
    for parts in layout.directories & layout.files.keys():
        raise ArchiveError(f"{'/'.join(parts) or '.'!r} is both a file and a directory")
    return layout


def payload_root(directories: set[Parts], files: dict[Parts, Member]) -> Parts:
    top_level = {parts[0] for parts in (*directories, *files) if parts}
    candidates: list[Parts] = [(), *((name,) for name in top_level if len(top_level) == 1)]
    for root in candidates:
        if any((*root, name) in directories for name in PAYLOAD_DIRECTORIES):
            return root
    raise ArchiveError("the archive needs an 'include' or 'lib' directory, at its root or in its only top-level directory")


def write_payload(layout: Layout, root: Path) -> None:
    for parts in sorted(layout.directories):
        root.joinpath(*parts).mkdir(exist_ok=True)
    for parts, member in layout.files.items():
        path = root.joinpath(*parts)
        with member.open() as source, path.open("xb") as target:
            shutil.copyfileobj(source, target)
        path.chmod(0o755 if member.mode & EXECUTABLE_BITS else 0o644)
    for parts in layout.directories:
        root.joinpath(*parts).chmod(0o755)


def write_receipt(payload: Path, sha256: str) -> None:
    receipt = payload / RECEIPT
    if receipt.is_dir():
        shutil.rmtree(receipt)
    receipt.unlink(missing_ok=True)
    receipt.write_text(f"{sha256}\n", encoding="ascii")
    receipt.chmod(0o644)


def open_archive(path: Path) -> BinaryIO:
    source = open(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb")
    status = os.fstat(source.fileno())
    problem = None
    if not stat.S_ISREG(status.st_mode):
        problem = "the archive is not a regular file"
    elif status.st_size > MAX_ARCHIVE_BYTES:
        problem = f"the archive is larger than {MAX_ARCHIVE_BYTES} bytes"
    if problem:
        source.close()
        raise ArchiveError(problem)
    return source


def verify(source: BinaryIO, sha256: str) -> None:
    if not SHA256.fullmatch(sha256):
        raise ArchiveError(f"{sha256!r} is not 64 lowercase hex digits")
    actual = hashlib.file_digest(source, "sha256").hexdigest()
    if actual != sha256:
        raise ArchiveError(f"the archive's SHA-256 is {actual}, not {sha256}")
    source.seek(0)


READERS = {"tar.gz": tar_members, "zip": zip_members}


def install(archive: Path, sha256: str, archive_format: str, native_directory: Path) -> None:
    with open_archive(archive) as source:
        verify(source, sha256)
        with READERS[archive_format](source) as members:
            layout = plan_layout(members)
            root = payload_root(*layout)
            native_directory.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(prefix=".stage-", dir=native_directory) as stage:
                tree = Path(stage, "tree")
                write_payload(layout, tree)
                payload = tree.joinpath(*root)
                write_receipt(payload, sha256)
                payload.rename(native_directory / sha256)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Verify a native archive and unpack it into Blood's package cache.")
    parser.add_argument("archive", type=Path)
    parser.add_argument("sha256")
    parser.add_argument("format", choices=sorted(READERS))
    parser.add_argument("native_directory", type=Path)
    options = parser.parse_args(argv)
    try:
        install(options.archive, options.sha256, options.format, options.native_directory)
    except (ArchiveError, OSError, EOFError, UnicodeDecodeError, NotImplementedError, tarfile.TarError, zipfile.BadZipFile, zlib.error) as error:
        print(f"native archive {options.sha256}: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
