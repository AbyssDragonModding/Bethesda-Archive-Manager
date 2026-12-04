<*
 Compression codecs used by Bethesda archives:
  - zlib (Oblivion .. Skyrim LE BSA, Fallout 4 / Starfield BA2)
  - LZ4 frame (Skyrim SE BSA v105)
  - LZ4 block (Starfield BA2 v3)
*>
module bam::formats::codec;
import std::io, std::compression::deflate, std::hash::adler32, std::math;
import bam::formats::bin;

excuse CORRUPT_STREAM, UNSUPPORTED_STREAM, SIZE_MISMATCH;

enum Codec : char
{
	NONE,
	ZLIB,
	LZ4_FRAME,
	LZ4_BLOCK,
}

fn String Codec.label(self)
{
	switch (self)
	{
		case NONE: return "uncompressed";
		case ZLIB: return "zlib";
		case LZ4_FRAME: return "LZ4 frame";
		case LZ4_BLOCK: return "LZ4 block";
	}
}

<*
 Decompresses `input` into a new buffer of exactly `expected_size` bytes.
*>
fn char[]? decompress(Allocator allocator, Codec codec, char[] input, sz expected_size)
{
	// An empty file has no compressed stream at all: TES4 BSAs store just the
	// 4-byte size (0), as for the empty .txt notes of Oblivion's menu textures.
	if (expected_size == 0) return alloc::alloc_array(allocator, char, 1)[:0];
	switch (codec)
	{
		case NONE:
			char[] out = alloc::alloc_array(allocator, char, expected_size);
			if (input.len < expected_size) return SIZE_MISMATCH~;
			out[..] = input[:expected_size];
			return out;
		case ZLIB:
			return zlib_decompress(allocator, input, expected_size);
		case LZ4_FRAME:
			return lz4_frame_decompress(allocator, input, expected_size);
		case LZ4_BLOCK:
			char[] out = alloc::alloc_array(allocator, char, expected_size);
			defer catch alloc::free(allocator, out.ptr);
			sz written = lz4_block_decompress(input, out)!;
			if (written != expected_size) return SIZE_MISMATCH~;
			return out;
	}
}

<*
 Compresses `input`. `level` 1..9 applies to zlib; LZ4 uses its fast mode.
*>
fn char[]? compress(Allocator allocator, Codec codec, char[] input, int level = 6)
{
	switch (codec)
	{
		case NONE:
			char[] out = alloc::alloc_array(allocator, char, input.len);
			out[..] = input[..];
			return out;
		case ZLIB:
			return zlib_compress(allocator, input, level);
		case LZ4_FRAME:
			return lz4_frame_compress(allocator, input);
		case LZ4_BLOCK:
			return lz4_block_compress(allocator, input);
	}
}

// ---------------------------------------------------------------- zlib

fn char[]? zlib_decompress(Allocator allocator, char[] input, sz expected_size)
{
	if (input.len < 6) return CORRUPT_STREAM~;
	char cmf = input[0];
	char flg = input[1];
	if ((cmf & 0x0F) != 8 || (((uint)cmf << 8) | flg) % 31 != 0) return CORRUPT_STREAM~;
	if (flg & 0x20) return UNSUPPORTED_STREAM~; // preset dictionary
	char[] raw = deflate::decompress(allocator, input[2..])!;
	if (raw.len != expected_size)
	{
		alloc::free(allocator, raw.ptr);
		return SIZE_MISMATCH~;
	}
	return raw;
}

fn char[]? zlib_compress(Allocator allocator, char[] input, int level = 6)
{
	level = math::clamp(level, deflate::MIN_LEVEL, deflate::MAX_LEVEL);
	@pool()
	{
		char[] raw = deflate::compress(tmem, input, level)!;
		char[] out = alloc::alloc_array(allocator, char, raw.len + 6);
		out[0] = 0x78;
		switch
		{
			case level <= 1: out[1] = 0x01;
			case level <= 5: out[1] = 0x5E;
			case level <= 6: out[1] = 0x9C;
			default:         out[1] = 0xDA;
		}
		out[2:raw.len] = raw[..];
		uint adler = adler32::hash(input);
		sz p = raw.len + 2;
		out[p] = (char)(adler >> 24);
		out[p + 1] = (char)(adler >> 16);
		out[p + 2] = (char)(adler >> 8);
		out[p + 3] = (char)adler;
		return out;
	};
}

// ---------------------------------------------------------------- LZ4 block

const int LZ4_MIN_MATCH = 4;
const int LZ4_LAST_LITERALS = 5;
const int LZ4_MF_LIMIT = 12;
const int LZ4_HASH_BITS = 16;

<* Decodes one LZ4 block into `out`. Returns the number of bytes written. *>
fn sz? lz4_block_decompress(char[] input, char[] out) => lz4_block_decompress_at(input, out, 0);

<*
 Decodes one LZ4 block into `out` starting at `start`. Matches may reach back
 before `start` (linked blocks of an LZ4 frame). Returns the bytes written.
*>
fn sz? lz4_block_decompress_at(char[] input, char[] out, sz start)
{
	sz ip = 0;
	sz op = start;
	sz in_len = input.len;
	sz out_len = out.len;
	while (ip < in_len)
	{
		char token = input[ip++];
		sz lit = (sz)(token >> 4);
		if (lit == 15)
		{
			while (true)
			{
				if (ip >= in_len) return CORRUPT_STREAM~;
				char b = input[ip++];
				lit += b;
				if (b != 255) break;
			}
		}
		if (ip + lit > in_len || op + lit > out_len) return CORRUPT_STREAM~;
		out[op:lit] = input[ip:lit];
		ip += lit;
		op += lit;
		if (ip >= in_len) break; // last sequence: literals only
		if (ip + 2 > in_len) return CORRUPT_STREAM~;
		sz offset = (sz)input[ip] | (sz)input[ip + 1] << 8;
		ip += 2;
		if (offset == 0 || offset > op) return CORRUPT_STREAM~;
		sz mlen = (sz)(token & 0x0F);
		if (mlen == 15)
		{
			while (true)
			{
				if (ip >= in_len) return CORRUPT_STREAM~;
				char b = input[ip++];
				mlen += b;
				if (b != 255) break;
			}
		}
		mlen += LZ4_MIN_MATCH;
		if (op + mlen > out_len) return CORRUPT_STREAM~;
		sz src = op - offset;
		if (offset >= mlen)
		{
			out[op:mlen] = out[src:mlen];
			op += mlen;
		}
		else
		{
			for (sz i = 0; i < mlen; i++) out[op++] = out[src + i];
		}
	}
	return op - start;
}

fn sz lz4_bound(sz n) => n + n / 255 + 16;

macro uint lz4_hash(uint seq, uint bits) => (seq * 2654435761u) >> (32 - bits);

macro void lz4_emit_length(char* out, sz* op, sz len)
{
	while (len >= 255)
	{
		out[(*op)++] = 255;
		len -= 255;
	}
	out[(*op)++] = (char)len;
}

<* Greedy single-pass LZ4 block compressor (compatible with the reference decoder). *>
fn char[]? lz4_block_compress(Allocator allocator, char[] input)
{
	char[] out = alloc::alloc_array(allocator, char, lz4_bound(input.len));
	sz written = lz4_block_compress_into(input, out);
	char* shrunk = alloc::realloc(allocator, out.ptr, math::max(written, (sz)1));
	return shrunk[:written];
}

fn sz lz4_block_compress_into(char[] input, char[] out_slice)
{
	char* out = out_slice.ptr;
	sz n = input.len;
	sz op = 0;
	sz anchor = 0;
	if (n >= LZ4_MF_LIMIT + 1)
	{
		@pool()
		{
			// smaller inputs get a smaller table: clearing 256 KB per small file dominates otherwise
			uint bits = 10;
			while (bits < LZ4_HASH_BITS && ((sz)1 << bits) < n) bits++;
			int[] table = alloc::alloc_array(tmem, int, (sz)1 << bits);
			table[..] = -1;
			sz ip = 0;
			sz match_limit = n - LZ4_MF_LIMIT;
			sz end_match = n - LZ4_LAST_LITERALS;
			while (ip < match_limit)
			{
				uint seq = bin::read_u32_at(input, ip);
				uint h = lz4_hash(seq, bits);
				sz candidate = table[h];
				table[h] = (int)ip;
				if (candidate < 0 || ip - candidate > 65535 || bin::read_u32_at(input, candidate) != seq)
				{
					ip++;
					continue;
				}
				// extend the match forward
				sz mlen = LZ4_MIN_MATCH;
				while (ip + mlen < end_match && input[candidate + mlen] == input[ip + mlen]) mlen++;
				// extend backwards over pending literals
				while (ip > anchor && candidate > 0 && input[ip - 1] == input[candidate - 1])
				{
					ip--;
					candidate--;
					mlen++;
				}
				sz lit = ip - anchor;
				sz token_pos = op++;
				char token = 0;
				if (lit >= 15)
				{
					token = 0xF0;
					lz4_emit_length(out, &op, lit - 15);
				}
				else
				{
					token = (char)(lit << 4);
				}
				out[op:lit] = input[anchor:lit];
				op += lit;
				sz offset = ip - candidate;
				out[op++] = (char)offset;
				out[op++] = (char)(offset >> 8);
				sz ml = mlen - LZ4_MIN_MATCH;
				if (ml >= 15)
				{
					token |= 0x0F;
					lz4_emit_length(out, &op, ml - 15);
				}
				else
				{
					token |= (char)ml;
				}
				out[token_pos] = token;
				ip += mlen;
				anchor = ip;
				if (ip - 2 >= 0 && ip - 2 < match_limit) table[lz4_hash(bin::read_u32_at(input, ip - 2), bits)] = (int)(ip - 2);
			}
		};
	}
	// trailing literals
	sz lit = n - anchor;
	if (lit >= 15)
	{
		out[op++] = 0xF0;
		lz4_emit_length(out, &op, lit - 15);
	}
	else
	{
		out[op++] = (char)(lit << 4);
	}
	out_slice[op:lit] = input[anchor:lit];
	op += lit;
	return op;
}

// ---------------------------------------------------------------- LZ4 frame

const uint LZ4_FRAME_MAGIC = 0x184D2204;
const sz LZ4_FRAME_BLOCK = 4 * 1024 * 1024;

fn char[]? lz4_frame_decompress(Allocator allocator, char[] input, sz expected_size)
{
	Reader r = bin::reader(input);
	if (r.u32()! != LZ4_FRAME_MAGIC) return CORRUPT_STREAM~;
	char flg = r.u8()!;
	r.u8()!; // BD
	if ((flg >> 6) != 1) return UNSUPPORTED_STREAM~;
	bool block_checksum = (flg & 0x10) != 0;
	if (flg & 0x08) r.skip(8)!; // content size
	if (flg & 0x01) r.skip(4)!; // dictionary id
	r.u8()!; // header checksum
	char[] out = alloc::alloc_array(allocator, char, expected_size);
	defer catch alloc::free(allocator, out.ptr);
	sz op = 0;
	while (true)
	{
		uint block = r.u32()!;
		if (block == 0) break;
		bool raw = (block & 0x80000000) != 0;
		sz size = block & 0x7FFFFFFF;
		char[] data = r.bytes(size)!;
		if (raw)
		{
			if (op + size > expected_size) return SIZE_MISMATCH~;
			out[op:size] = data[..];
			op += size;
		}
		else
		{
			op += lz4_block_decompress_at(data, out, op)!;
		}
		if (block_checksum) r.skip(4)!;
	}
	if (op != expected_size) return SIZE_MISMATCH~;
	return out;
}

fn char[]? lz4_frame_compress(Allocator allocator, char[] input)
{
	sz blocks = (input.len + LZ4_FRAME_BLOCK - 1) / LZ4_FRAME_BLOCK;
	sz cap = 7 + 8 + 4 + (blocks + 1) * 4 + lz4_bound(input.len) + blocks * 16;
	char[] out = alloc::alloc_array(allocator, char, cap);
	sz op = 0;
	bin::put_u32(out, op, LZ4_FRAME_MAGIC);
	op += 4;
	char flg = 0x60 | 0x08; // version 01, independent blocks, content size present
	char bd = 0x70;         // 4 MB max block size
	out[op++] = flg;
	out[op++] = bd;
	bin::put_u64(out, op, (ulong)input.len);
	op += 8;
	out[op] = (char)((xxh32(out[4:10], 0) >> 8) & 0xFF);
	op++;
	@pool()
	{
		char[] scratch = alloc::alloc_array(tmem, char, lz4_bound(math::min(LZ4_FRAME_BLOCK, input.len)));
		for (sz pos = 0; pos < input.len; pos += LZ4_FRAME_BLOCK)
		{
			sz len = math::min(LZ4_FRAME_BLOCK, input.len - pos);
			char[] chunk = input[pos:len];
			sz clen = lz4_block_compress_into(chunk, scratch);
			if (clen >= len)
			{
				bin::put_u32(out, op, (uint)len | 0x80000000);
				op += 4;
				out[op:len] = chunk[..];
				op += len;
			}
			else
			{
				bin::put_u32(out, op, (uint)clen);
				op += 4;
				out[op:clen] = scratch[:clen];
				op += clen;
			}
		}
	};
	bin::put_u32(out, op, 0);
	op += 4;
	char* shrunk = alloc::realloc(allocator, out.ptr, op);
	return shrunk[:op];
}

// ---------------------------------------------------------------- XXH32 (frame header checksum)

const uint XXH_P1 = 2654435761u;
const uint XXH_P2 = 2246822519u;
const uint XXH_P3 = 3266489917u;
const uint XXH_P4 = 668265263u;
const uint XXH_P5 = 374761393u;

macro uint rotl32(uint x, uint r) => (x << r) | (x >> (32 - r));

fn uint xxh32(char[] data, uint seed)
{
	sz len = data.len;
	sz p = 0;
	uint h;
	if (len >= 16)
	{
		uint v1 = seed + XXH_P1 + XXH_P2;
		uint v2 = seed + XXH_P2;
		uint v3 = seed;
		uint v4 = seed - XXH_P1;
		while (p + 16 <= len)
		{
			v1 = rotl32(v1 + bin::read_u32_at(data, p) * XXH_P2, 13) * XXH_P1;
			v2 = rotl32(v2 + bin::read_u32_at(data, p + 4) * XXH_P2, 13) * XXH_P1;
			v3 = rotl32(v3 + bin::read_u32_at(data, p + 8) * XXH_P2, 13) * XXH_P1;
			v4 = rotl32(v4 + bin::read_u32_at(data, p + 12) * XXH_P2, 13) * XXH_P1;
			p += 16;
		}
		h = rotl32(v1, 1) + rotl32(v2, 7) + rotl32(v3, 12) + rotl32(v4, 18);
	}
	else
	{
		h = seed + XXH_P5;
	}
	h += (uint)len;
	while (p + 4 <= len)
	{
		h = rotl32(h + bin::read_u32_at(data, p) * XXH_P3, 17) * XXH_P4;
		p += 4;
	}
	while (p < len)
	{
		h = rotl32(h + (uint)data[p] * XXH_P5, 11) * XXH_P1;
		p++;
	}
	h ^= h >> 15;
	h *= XXH_P2;
	h ^= h >> 13;
	h *= XXH_P3;
	h ^= h >> 16;
	return h;
}
