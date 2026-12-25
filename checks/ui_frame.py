from __future__ import annotations

import sys

from PIL import Image

PIXEL_SIZE = (1280, 800)
CONTRAST = 128


def main() -> int:
    with Image.open(sys.argv[1], formats=["PNG"]) as frame:
        frame.load()
        ranges = frame.convert("RGB").getextrema()
        assert frame.size == PIXEL_SIZE, f"frame is {frame.size}, not {PIXEL_SIZE}"
        assert all(high - low >= CONTRAST for low, high in ranges), f"frame is blank: {ranges}"
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
