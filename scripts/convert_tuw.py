"""Shrinks a TextureUp weight file (TUW1, all f32) to TUW2 for BAM.

usage: python scripts/convert_tuw.py <in.tuw> <out.tuw>

TUW2 is TUW1 with a type byte after each tensor's name (0 f32, 1 f16). The
conv weights (4-D tensors) are stored as f16: the GPU runs them as f16
anyway, rounded to nearest even exactly as BAM's f32_to_f16 does, so the
network's results are bit for bit the same and the file is about half the
size. Biases and PReLU slopes (1-D) stay f32. Only the standard library.

The TUW1 files come from TextureUp's scripts/convert_pth.py, which reads the
official Real-ESRGAN .pth releases with a restricted unpickler.
"""
import struct, sys


def f32_to_f16_bits(f32_bits):
    """BAM's gpu::f32_to_f16 (round to nearest even), on the raw f32 bits."""
    x = f32_bits
    sign = (x >> 16) & 0x8000
    e = ((x >> 23) & 0xFF) - 127 + 15
    mant = x & 0x7FFFFF
    if e <= 0:
        if e < -10:
            return sign
        mant |= 0x800000
        shift = 14 - e
        h = mant >> shift
        rem = mant & ((1 << shift) - 1)
        mid = 1 << (shift - 1)
        if rem > mid or (rem == mid and (h & 1)):
            h += 1
        return sign | h
    if e >= 31:
        return sign | 0x7C00
    h = sign | (e << 10) | (mant >> 13)
    rem = mant & 0x1FFF
    if rem > 0x1000 or (rem == 0x1000 and (h & 1)):
        h += 1
    return h


def main():
    src, dst = sys.argv[1], sys.argv[2]
    b = open(src, "rb").read()
    if b[:4] != b"TUW1":
        raise SystemExit("not a TUW1 file")
    n = struct.unpack_from("<I", b, 4)[0]
    pos = 8
    out = bytearray(b"TUW2" + struct.pack("<I", n))
    halves = 0
    for _ in range(n):
        ln = struct.unpack_from("<H", b, pos)[0]
        name = b[pos + 2:pos + 2 + ln]
        pos += 2 + ln
        nd = struct.unpack_from("<I", b, pos)[0]
        dims = struct.unpack_from(f"<{nd}I", b, pos + 4)
        pos += 4 + 4 * nd
        count = 1
        for d in dims:
            count *= d
        data = b[pos:pos + 4 * count]
        pos += 4 * count
        half = nd == 4
        out += struct.pack("<H", ln) + name + bytes([1 if half else 0]) + struct.pack(f"<I{nd}I", nd, *dims)
        if half:
            bits = struct.unpack(f"<{count}I", data)
            out += struct.pack(f"<{count}H", *(f32_to_f16_bits(v) for v in bits))
            halves += 1
        else:
            out += data
    open(dst, "wb").write(out)
    print(f"{n} tensors ({halves} as f16): {len(b)} -> {len(out)} bytes -> {dst}")


if __name__ == "__main__":
    main()
