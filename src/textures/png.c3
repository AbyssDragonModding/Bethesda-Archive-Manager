<*
 PNG writing, for textures handed to other programs (model export): 8-bit
 RGBA, or RGB when every pixel is opaque. Each row is stored with the Sub or
 Up filter, whichever gives the smaller sum (a cheap stand-in for zlib's
 own search), then deflated by bam::formats::codec.
*>
module bam::textures;
import std::io, std::collections::list;
import bam::formats::codec;

uint[256] crc_table @private;

fn void make_crc_table() @init @private
{
	for (uint n = 0; n < 256; n++)
	{
		uint c = n;
		for (int k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
		crc_table[n] = c;
	}
}

fn uint crc32(char[] data, uint crc = 0)
{
	uint c = ~crc;
	foreach (b : data) c = crc_table[(c ^ b) & 0xFF] ^ (c >> 8);
	return ~c;
}

fn void put_be32(List{char}* out, uint v) @private
{
	out.push((char)(v >> 24));
	out.push((char)(v >> 16));
	out.push((char)(v >> 8));
	out.push((char)v);
}

fn void chunk(List{char}* out, String type, char[] data) @private
{
	put_be32(out, (uint)data.len);
	sz start = out.len();
	out.push_all((char[])type);
	out.push_all(data);
	put_be32(out, crc32(out.array_view()[start..]));
}

<* `img` as a PNG file (allocated with `allocator`); `keep_alpha` false: RGB only. *>
fn char[]? encode_png(Image* img, Allocator allocator, bool keep_alpha = true)
{
	bool alpha = keep_alpha && img.has_alpha();
	uint ch = alpha ? 4 : 3;
	sz stride = (sz)img.width * ch;
	char[] raw = mem::talloc_array(char, (stride + 1) * img.height);
	char[] row = mem::talloc_array(char, stride);
	char[] prev = mem::talloc_array(char, stride);
	char[] sub = mem::talloc_array(char, stride);
	char[] up = mem::talloc_array(char, stride);
	prev[..] = 0;
	for (uint y = 0; y < img.height; y++)
	{
		for (uint x = 0; x < img.width; x++)
		{
			sz s = ((sz)y * img.width + x) * 4;
			row[(sz)x * ch : ch] = img.px[s : ch];
		}
		ulong sum_sub;
		ulong sum_up;
		for (sz i = 0; i < stride; i++)
		{
			sub[i] = row[i] - (i >= ch ? row[i - ch] : 0);
			up[i] = row[i] - prev[i];
			sum_sub += (ulong)(sub[i] < 128 ? (int)sub[i] : 256 - (int)sub[i]);
			sum_up += (ulong)(up[i] < 128 ? (int)up[i] : 256 - (int)up[i]);
		}
		sz o = (sz)y * (stride + 1);
		bool use_up = y > 0 && sum_up < sum_sub;
		raw[o] = use_up ? 2 : 1;
		if (use_up) { raw[o + 1 : stride] = up[..]; } else { raw[o + 1 : stride] = sub[..]; }
		prev[..] = row[..];
	}
	char[] z = codec::zlib_compress(mem, raw)!;   // (not tmem: it frees its own temporary memory)
	defer free(z.ptr);
	List{char} out;
	out.init(allocator, z.len + 64);
	out.push_all({ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A });
	char[13] ihdr;
	ihdr[0] = (char)(img.width >> 24); ihdr[1] = (char)(img.width >> 16); ihdr[2] = (char)(img.width >> 8); ihdr[3] = (char)img.width;
	ihdr[4] = (char)(img.height >> 24); ihdr[5] = (char)(img.height >> 16); ihdr[6] = (char)(img.height >> 8); ihdr[7] = (char)img.height;
	ihdr[8] = 8;
	ihdr[9] = alpha ? 6 : 2;
	chunk(&out, "IHDR", &ihdr);
	chunk(&out, "IDAT", z);
	chunk(&out, "IEND", {});
	return out.array_view();
}
