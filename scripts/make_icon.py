"""
Makes the exe icon from resources/icons/app-icon.png:

  resources/icons/app-icon.ico  16, 24, 32, 48, 64 and 256 px (for anything that wants an .ico)
  resources/icons/app-icon.res  the same images as a compiled Windows resource (RT_ICON +
                                RT_GROUP_ICON), linked into both exes by project.json's
                                link-args, so building needs no rc.exe
  resources/icons/app-icon-128.rgba  128 x 128 raw RGBA pixels, embedded in the launcher
                                for the logo in its window (Raven takes pixels, not PNGs)

Both outputs are committed; run this again only when the PNG changes:

  python scripts/make_icon.py

Needs Pillow. Sizes below 256 are stored as 32-bit BMPs (every Windows version and tool
reads those); 256 is stored as a PNG, as Windows itself does.
"""
import io
import struct
import sys
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "resources" / "icons" / "app-icon.png"
ICO = ROOT / "resources" / "icons" / "app-icon.ico"
RES = ROOT / "resources" / "icons" / "app-icon.res"
RGBA = ROOT / "resources" / "icons" / "app-icon-128.rgba"
SIZES = [16, 24, 32, 48, 64, 256]


def scaled(img: Image.Image, size: int) -> Image.Image:
    # Pillow resizes RGBA premultiplied, so transparent pixels don't bleed into the edges.
    return img.resize((size, size), Image.Resampling.LANCZOS, reducing_gap=3.0)


def bmp_entry(img: Image.Image) -> bytes:
    """A DIB as an .ico stores it: BITMAPINFOHEADER with double height, BGRA rows bottom-up, AND mask."""
    w, h = img.size
    header = struct.pack("<IiiHHIIiiII", 40, w, h * 2, 1, 32, 0, 0, 0, 0, 0, 0)
    px = img.tobytes("raw", "BGRA")
    stride = w * 4
    rows = b"".join(px[y * stride:(y + 1) * stride] for y in reversed(range(h)))
    # AND mask: 1 bit per pixel, rows padded to 32 bits; 1 = transparent.
    mask_stride = ((w + 31) // 32) * 4
    alpha = img.getchannel("A").tobytes()
    mask = bytearray()
    for y in reversed(range(h)):
        row = bytearray(mask_stride)
        for x in range(w):
            if alpha[y * w + x] == 0:
                row[x // 8] |= 0x80 >> (x % 8)
        mask += row
    return header + rows + bytes(mask)


def png_entry(img: Image.Image) -> bytes:
    out = io.BytesIO()
    img.save(out, format="PNG", optimize=True)
    return out.getvalue()


def main() -> int:
    src = Image.open(SRC).convert("RGBA")
    if src.size[0] != src.size[1]:
        print(f"{SRC} is not square: {src.size}", file=sys.stderr)
        return 1
    images = []
    for size in SIZES:
        img = scaled(src, size)
        images.append((size, png_entry(img) if size >= 256 else bmp_entry(img)))

    # .ico: ICONDIR, ICONDIRENTRY[n], image data
    count = len(images)
    offset = 6 + 16 * count
    ico = bytearray(struct.pack("<HHH", 0, 1, count))
    for size, data in images:
        b = 0 if size >= 256 else size
        ico += struct.pack("<BBBBHHII", b, b, 0, 0, 1, 32, len(data), offset)
        offset += len(data)
    for _, data in images:
        ico += data
    ICO.write_bytes(bytes(ico))

    # .res: an empty first entry, one RT_ICON (3) per image, then RT_GROUP_ICON (14) #1.
    def resource(type_id: int, name_id: int, flags: int, data: bytes) -> bytes:
        header = struct.pack("<II", len(data), 32)
        header += struct.pack("<HHHH", 0xFFFF, type_id, 0xFFFF, name_id)
        header += struct.pack("<IHHII", 0, flags, 0x0409, 0, 0)
        pad = (-len(data)) % 4
        return header + data + b"\0" * pad

    res = bytearray(struct.pack("<II", 0, 32) + struct.pack("<HHHH", 0xFFFF, 0, 0xFFFF, 0) + bytes(16))
    group = bytearray(struct.pack("<HHH", 0, 1, count))
    for icon_id, (size, data) in enumerate(images, start=1):
        res += resource(3, icon_id, 0x1010, data)
        b = 0 if size >= 256 else size
        group += struct.pack("<BBBBHHIH", b, b, 0, 0, 1, 32, len(data), icon_id)
    res += resource(14, 1, 0x1030, bytes(group))
    RES.write_bytes(bytes(res))

    RGBA.write_bytes(scaled(src, 128).tobytes("raw", "RGBA"))

    print(f"wrote {RGBA.relative_to(ROOT)}, {ICO.relative_to(ROOT)} ({len(ico)} bytes) and {RES.relative_to(ROOT)} ({len(res)} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
