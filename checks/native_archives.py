from __future__ import annotations

import argparse
from collections.abc import Iterable
import io
from pathlib import Path
import stat
import struct
import tarfile
from typing import NamedTuple
import zipfile
import zlib

NOT_REGULAR = "is not a regular file or a directory"
UNSAFE_PATH = "unsafe member path"
SPECIAL_BITS = "has special mode bits"
NO_PAYLOAD = "needs an 'include' or 'lib' directory"
STORED_LIMIT = 0xFFFF


class Entry(NamedTuple):
    name: str
    text: str = ""
    mode: int = 0o644
    type: bytes = tarfile.REGTYPE


def directory(name: str, mode: int = 0o755) -> Entry:
    return Entry(name, mode=mode, type=tarfile.DIRTYPE)


def payload(prefix: str, answer: int) -> list[Entry]:
    return [
        directory(f"{prefix}include"),
        Entry(f"{prefix}include/answer.h", f"#define ANSWER {answer}\n", 0o600),
        Entry(f"{prefix}include/nested/generate.sh", "#!/bin/sh\n", 0o750),
        directory(f"{prefix}lib"),
        Entry(f"{prefix}lib/empty"),
        Entry(f"{prefix}.archive-sha256", "bundled\n"),
    ]


def gzip_stored(data: bytes) -> bytes:
    blocks = [data[start : start + STORED_LIMIT] for start in range(0, len(data), STORED_LIMIT)]
    deflated = b"".join(
        struct.pack("<BHH", block is blocks[-1], len(block), len(block) ^ STORED_LIMIT) + block for block in blocks
    )
    return b"\x1f\x8b\x08\0\0\0\0\0\0\xff" + deflated + struct.pack("<II", zlib.crc32(data), len(data))


def tar(entries: Iterable[Entry]) -> bytes:
    output = io.BytesIO()
    with tarfile.open(fileobj=output, mode="w", format=tarfile.GNU_FORMAT, encoding="utf-8") as archive:
        for entry in entries:
            header = tarfile.TarInfo(entry.name)
            header.mode, header.type = entry.mode, entry.type
            header.linkname = "answer.h" if entry.type in (tarfile.SYMTYPE, tarfile.LNKTYPE) else ""
            content = entry.text.encode()
            header.size = len(content)
            archive.addfile(header, io.BytesIO(content))
    return output.getvalue()


def tar_gz(*entries: Entry) -> bytes:
    return gzip_stored(tar(entries))


def zipped(*entries: Entry) -> bytes:
    file_types = {tarfile.REGTYPE: stat.S_IFREG, tarfile.DIRTYPE: stat.S_IFDIR, tarfile.SYMTYPE: stat.S_IFLNK}
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w") as archive:
        for entry in entries:
            header = zipfile.ZipInfo(entry.name + "/" * (entry.type == tarfile.DIRTYPE))
            header.create_system = 3
            header.external_attr = (file_types[entry.type] | entry.mode) << 16
            archive.writestr(header, entry.text)
    return output.getvalue()


def with_corrupt_second_header(archive: bytes) -> bytes:
    damaged = bytearray(archive)
    damaged[tarfile.BLOCKSIZE] ^= 1
    return gzip_stored(bytes(damaged))


GOOD = {
    "flat.tar.gz": tar_gz(directory("./", 0o2755), *payload("./", 40)),
    "wrapped.tar.gz": tar_gz(*payload("answer-1.0/", 40)),
    "flat.zip": zipped(*payload("", 2)),
    "wrapped.zip": zipped(*payload("answer-1.0/", 2)),
    "android.tar.gz": tar_gz(*payload("", 28)),
}
HEADER = Entry("include/answer.h")
UNSAFE = {
    "symlink.tar.gz": (tar_gz(HEADER, Entry("include/link.h", type=tarfile.SYMTYPE)), NOT_REGULAR),
    "hardlink.tar.gz": (tar_gz(HEADER, Entry("include/link.h", type=tarfile.LNKTYPE)), NOT_REGULAR),
    "fifo.tar.gz": (tar_gz(HEADER, Entry("include/fifo", type=tarfile.FIFOTYPE)), NOT_REGULAR),
    "character-device.tar.gz": (tar_gz(HEADER, Entry("include/null", type=tarfile.CHRTYPE)), NOT_REGULAR),
    "block-device.tar.gz": (tar_gz(HEADER, Entry("include/disk", type=tarfile.BLKTYPE)), NOT_REGULAR),
    "traversal.tar.gz": (tar_gz(HEADER, Entry("include/../../escape")), UNSAFE_PATH),
    "absolute.tar.gz": (tar_gz(HEADER, Entry("/include/answer.h")), UNSAFE_PATH),
    "drive.tar.gz": (tar_gz(HEADER, Entry("C:include/answer.h")), UNSAFE_PATH),
    "backslash.tar.gz": (tar_gz(HEADER, Entry("include\\..\\escape")), UNSAFE_PATH),
    "control.tar.gz": (tar_gz(HEADER, Entry("include/line\nbreak.h")), UNSAFE_PATH),
    "not-utf-8.tar.gz": (tar_gz(HEADER, Entry("include/\udcff.h")), "is not UTF-8"),
    "setuid-file.tar.gz": (tar_gz(Entry("include/answer.h", mode=0o4755)), SPECIAL_BITS),
    "setgid-file.tar.gz": (tar_gz(Entry("include/answer.h", mode=0o2755)), SPECIAL_BITS),
    "sticky-directory.tar.gz": (tar_gz(directory("include", 0o1755)), SPECIAL_BITS),
    "setuid-directory.tar.gz": (tar_gz(directory("include", 0o4755)), SPECIAL_BITS),
    "file-as-directory.tar.gz": (tar_gz(Entry("include"), HEADER), "is both a file and a directory"),
    "no-payload.tar.gz": (tar_gz(Entry("share/answer.h")), NO_PAYLOAD),
    "two-wrappers.tar.gz": (tar_gz(Entry("a/include/answer.h"), Entry("b/include/answer.h")), NO_PAYLOAD),
    "payload-file.tar.gz": (tar_gz(Entry("include")), NO_PAYLOAD),
    "corrupt-header.tar.gz": (with_corrupt_second_header(tar([directory("include"), HEADER])), "a member header is corrupt"),
    "not-a-tarball.tar.gz": (b"not an archive", "not a gzip file"),
    "symlink.zip": (zipped(HEADER, Entry("include/link.h", "answer.h", type=tarfile.SYMTYPE)), NOT_REGULAR),
    "traversal.zip": (zipped(HEADER, Entry("../escape")), UNSAFE_PATH),
    "drive.zip": (zipped(HEADER, Entry("c:/include/answer.h")), UNSAFE_PATH),
    "backslash.zip": (zipped(HEADER, Entry("include\\escape")), UNSAFE_PATH),
    "setuid-file.zip": (zipped(Entry("include/answer.h", mode=0o4755)), SPECIAL_BITS),
    "no-payload.zip": (zipped(Entry("answer.h")), NO_PAYLOAD),
    "not-a-zip.zip": (b"not an archive", "File is not a zip file"),
}


def main() -> None:
    parser = argparse.ArgumentParser(description="Write the native archives that the checks unpack or expect to be refused.")
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    unsafe = output / "unsafe"
    unsafe.mkdir(parents=True)
    for name, archive in GOOD.items():
        (output / name).write_bytes(archive)
    for name, (archive, refusal) in UNSAFE.items():
        (unsafe / name).write_bytes(archive)
        (unsafe / f"{name}.refusal").write_text(refusal, encoding="utf-8")


if __name__ == "__main__":
    main()
