<*
 Texture processing for archive builds: DDS surfaces decoded to RGBA8,
 resampled (downscale, mipmaps) and block compressed again (BC1 … BC7).

 Pixels are straight-alpha RGBA8, rows top to bottom, 4 bytes each.
*>
module bam::textures;
import std::math, std::collections::list;
import bam::formats::dds;

excuse UNSUPPORTED_FORMAT, TRUNCATED_TEXTURE;

struct Image
{
	uint width;
	uint height;
	char[] px;
}

fn Image image_new(uint width, uint height, Allocator allocator)
{
	return { width, height, alloc::alloc_array(allocator, char, (sz)width * height * 4) };
}

fn void Image.free(&self, Allocator allocator)
{
	if (self.px.ptr) alloc::free(allocator, self.px.ptr);
	self.px = {};
}

<* True when some pixel is visibly transparent (encoders leave 254 / 255 noise on opaque ones). *>
fn bool Image.has_alpha(&self)
{
	for (sz i = 3; i < self.px.len; i += 4)
	{
		if (self.px[i] < 250) return true;
	}
	return false;
}

<* How a preview shows a texture's alpha channel. *>
enum AlphaView : char
{
	BLEND,    // the colour over a checkerboard, as transparent as its alpha
	COLOUR,   // the colour alone, opaque (alpha is often a gloss or specular mask)
	ALPHA,    // the alpha alone, as grey (white: opaque)
}

const char CHECKER_LIGHT = 0xB4;
const char CHECKER_DARK = 0x8C;

<*
 Writes the opaque pixel a preview shows for the straight-alpha pixel `s` at
 (x, y) into `d`. `cell`: the size of the checkerboard's squares, in pixels.
*>
fn void view_pixel(char* s, char* d, uint x, uint y, AlphaView view, uint cell)
{
	switch (view)
	{
		case COLOUR:
			d[0] = s[0]; d[1] = s[1]; d[2] = s[2];
		case ALPHA:
			d[0] = s[3]; d[1] = s[3]; d[2] = s[3];
		case BLEND:
			uint a = s[3];
			uint bg = ((x / cell + y / cell) & 1) ? CHECKER_DARK : CHECKER_LIGHT;
			for (int c = 0; c < 3; c++) d[c] = (char)(((uint)s[c] * a + bg * (255 - a) + 127) / 255);
	}
	d[3] = 255;
}

<* The format without its sRGB flag (BC7_UNORM_SRGB → BC7_UNORM). *>
fn char base_format(char dxgi)
{
	switch (dxgi)
	{
		case dds::DXGI_BC1_UNORM_SRGB: return dds::DXGI_BC1_UNORM;
		case dds::DXGI_BC2_UNORM_SRGB: return dds::DXGI_BC2_UNORM;
		case dds::DXGI_BC3_UNORM_SRGB: return dds::DXGI_BC3_UNORM;
		case dds::DXGI_BC7_UNORM_SRGB: return dds::DXGI_BC7_UNORM;
		case dds::DXGI_B8G8R8A8_UNORM_SRGB: return dds::DXGI_B8G8R8A8_UNORM;
		case dds::DXGI_R8G8B8A8_UNORM_SRGB: return dds::DXGI_R8G8B8A8_UNORM;
		default: return dxgi;
	}
}

<* Formats that can be stored with an alpha channel. *>
fn bool format_has_alpha(char dxgi)
{
	switch (base_format(dxgi))
	{
		case dds::DXGI_BC1_UNORM:
		case dds::DXGI_BC2_UNORM:
		case dds::DXGI_BC3_UNORM:
		case dds::DXGI_BC7_UNORM:
		case dds::DXGI_B8G8R8A8_UNORM:
		case dds::DXGI_R8G8B8A8_UNORM:
		case dds::DXGI_A8_UNORM:
			return true;
		default:
			return false;
	}
}

fn bool can_decode(char dxgi)
{
	switch (base_format(dxgi))
	{
		case dds::DXGI_BC1_UNORM:
		case dds::DXGI_BC2_UNORM:
		case dds::DXGI_BC3_UNORM:
		case dds::DXGI_BC4_UNORM:
		case dds::DXGI_BC4_SNORM:
		case dds::DXGI_BC5_UNORM:
		case dds::DXGI_BC5_SNORM:
		case dds::DXGI_BC7_UNORM:
		case dds::DXGI_B8G8R8A8_UNORM:
		case dds::DXGI_B8G8R8X8_UNORM:
		case dds::DXGI_R8G8B8A8_UNORM:
		case dds::DXGI_B5G6R5_UNORM:
		case dds::DXGI_R8_UNORM:
		case dds::DXGI_A8_UNORM:
		case dds::DXGI_R8G8_UNORM:
			return true;
		default:
			return false;
	}
}

fn bool can_encode(char dxgi)
{
	switch (base_format(dxgi))
	{
		case dds::DXGI_BC1_UNORM:
		case dds::DXGI_BC3_UNORM:
		case dds::DXGI_BC4_UNORM:
		case dds::DXGI_BC4_SNORM:
		case dds::DXGI_BC5_UNORM:
		case dds::DXGI_BC5_SNORM:
		case dds::DXGI_BC7_UNORM:
		case dds::DXGI_B8G8R8A8_UNORM:
			return true;
		default:
			return false;
	}
}

<* Decodes one block (16 pixels, 64 bytes RGBA) of a block-compressed format. *>
fn void decode_block(char dxgi, char* src, char[64]* out)
{
	switch (base_format(dxgi))
	{
		case dds::DXGI_BC1_UNORM:
			decode_bc1(src, out, true);
		case dds::DXGI_BC2_UNORM:
			decode_bc1(src + 8, out, false);
			for (int i = 0; i < 16; i++)
			{
				char nibble = (src[i / 2] >> (4 * (i & 1))) & 0xF;
				(*out)[i * 4 + 3] = nibble * 17;
			}
		case dds::DXGI_BC3_UNORM:
			decode_bc1(src + 8, out, false);
			decode_bc4(src, out, 3);
		case dds::DXGI_BC4_UNORM:
			decode_bc4(src, out, 0);
			for (int i = 0; i < 16; i++)
			{
				char v = (*out)[i * 4];
				(*out)[i * 4 + 1] = v;
				(*out)[i * 4 + 2] = v;
				(*out)[i * 4 + 3] = 255;
			}
		case dds::DXGI_BC4_SNORM:
			decode_bc4(src, out, 0, true);
			for (int i = 0; i < 16; i++)
			{
				char v = (*out)[i * 4];
				(*out)[i * 4 + 1] = v;
				(*out)[i * 4 + 2] = v;
				(*out)[i * 4 + 3] = 255;
			}
		case dds::DXGI_BC5_UNORM:
		case dds::DXGI_BC5_SNORM:
			bool signed = dxgi == dds::DXGI_BC5_SNORM;
			decode_bc4(src, out, 0, signed);
			decode_bc4(src + 8, out, 1, signed);
			for (int i = 0; i < 16; i++)
			{
				// a normal map: rebuild z so it survives a conversion to an RGB format
				float x = (*out)[i * 4] / 127.5f - 1;
				float y = (*out)[i * 4 + 1] / 127.5f - 1;
				float z = math::sqrt(math::max(0.0f, 1 - x * x - y * y));
				(*out)[i * 4 + 2] = (char)math::clamp((int)((z + 1) * 127.5f + 0.5f), 0, 255);
				(*out)[i * 4 + 3] = 255;
			}
		case dds::DXGI_BC7_UNORM:
			decode_bc7(src, out);
		default:
			(*out)[..] = 0;
	}
}

<* Decodes one mip level (`data` starts at it). *>
fn Image? decode(char dxgi, char[] data, uint width, uint height, Allocator allocator)
{
	if (!can_decode(dxgi)) return UNSUPPORTED_FORMAT~;
	if ((ulong)data.len < dds::mip_size(dxgi, width, height, 0)) return TRUNCATED_TEXTURE~;
	Image img = image_new(width, height, allocator);
	uint bb = dds::block_bytes(dxgi);
	if (bb)
	{
		uint bw = (width + 3) / 4;
		uint bh = (height + 3) / 4;
		char[64] block;
		for (uint by = 0; by < bh; by++)
		{
			for (uint bx = 0; bx < bw; bx++)
			{
				decode_block(dxgi, &data[((sz)by * bw + bx) * bb], &block);
				for (uint y = 0; y < 4 && by * 4 + y < height; y++)
				{
					for (uint x = 0; x < 4 && bx * 4 + x < width; x++)
					{
						sz o = ((sz)(by * 4 + y) * width + (sz)(bx * 4 + x)) * 4;
						sz b = (sz)(y * 4 + x) * 4;
						img.px[o:4] = block[b:4];
					}
				}
			}
		}
		return img;
	}
	sz bpp = dds::bits_per_pixel(dxgi) / 8;
	sz n = (sz)width * height;
	char dx = base_format(dxgi);
	for (sz i = 0; i < n; i++)
	{
		char* s = &data[i * bpp];
		char* d = &img.px[i * 4];
		switch (dx)
		{
			case dds::DXGI_R8G8B8A8_UNORM:
				d[0] = s[0]; d[1] = s[1]; d[2] = s[2]; d[3] = s[3];
			case dds::DXGI_B8G8R8A8_UNORM:
				d[0] = s[2]; d[1] = s[1]; d[2] = s[0]; d[3] = s[3];
			case dds::DXGI_B8G8R8X8_UNORM:
				d[0] = s[2]; d[1] = s[1]; d[2] = s[0]; d[3] = 255;
			case dds::DXGI_B5G6R5_UNORM:
				int[4] c;
				expand565((uint)s[0] | (uint)s[1] << 8, &c);
				d[0] = (char)c[0]; d[1] = (char)c[1]; d[2] = (char)c[2]; d[3] = 255;
			case dds::DXGI_R8_UNORM:
				d[0] = s[0]; d[1] = s[0]; d[2] = s[0]; d[3] = 255;
			case dds::DXGI_A8_UNORM:
				d[0] = 0; d[1] = 0; d[2] = 0; d[3] = s[0];
			case dds::DXGI_R8G8_UNORM:
				d[0] = s[0]; d[1] = s[1]; d[2] = 0; d[3] = 255;
			default:
				break;
		}
	}
	return img;
}

<* Encodes an image as one mip level of `dxgi` (can_encode() must be true), appended to `out`. *>
fn void encode(Image* img, char dxgi, List{char}* out)
{
	uint bb = dds::block_bytes(dxgi);
	char dx = base_format(dxgi);
	if (!bb)
	{
		// BGRA8
		sz n = (sz)img.width * img.height;
		for (sz i = 0; i < n; i++)
		{
			out.push(img.px[i * 4 + 2]);
			out.push(img.px[i * 4 + 1]);
			out.push(img.px[i * 4]);
			out.push(img.px[i * 4 + 3]);
		}
		return;
	}
	uint bw = (img.width + 3) / 4;
	uint bh = (img.height + 3) / 4;
	char[64] block;
	char[16] packed;
	for (uint by = 0; by < bh; by++)
	{
		for (uint bx = 0; bx < bw; bx++)
		{
			// edge blocks repeat the last row / column
			for (uint y = 0; y < 4; y++)
			{
				uint py = math::min(by * 4 + y, img.height - 1);
				for (uint x = 0; x < 4; x++)
				{
					uint pxx = math::min(bx * 4 + x, img.width - 1);
					sz o = ((sz)py * img.width + pxx) * 4;
					sz b = (sz)(y * 4 + x) * 4;
					block[b:4] = img.px[o:4];
				}
			}
			switch (dx)
			{
				case dds::DXGI_BC1_UNORM:
					encode_bc1(&block, &packed, true);
				case dds::DXGI_BC3_UNORM:
					encode_bc4(&block, 3, &packed);
					encode_bc1(&block, &packed[8], false);
				case dds::DXGI_BC4_UNORM:
				case dds::DXGI_BC4_SNORM:
					encode_bc4(&block, 0, &packed, dx == dds::DXGI_BC4_SNORM);
				case dds::DXGI_BC5_UNORM:
				case dds::DXGI_BC5_SNORM:
					encode_bc4(&block, 0, &packed, dx == dds::DXGI_BC5_SNORM);
					encode_bc4(&block, 1, &packed[8], dx == dds::DXGI_BC5_SNORM);
				case dds::DXGI_BC7_UNORM:
					encode_bc7(&block, &packed);
				default:
					packed[..] = 0;
			}
			out.push_all(packed[:bb]);
		}
	}
}

<*
 Decodes one mip level of a whole .dds file for looking at: the smallest level
 whose longer side is still at least `size` (or the smallest there is, when
 even the first is smaller). A 4K texture with mipmaps decodes a 512 × 512
 level for size 512, not the 4K one.
*>
fn Image? decode_for_view(char[] bytes, uint size, Allocator allocator)
{
	DdsInfo info = dds::parse(bytes)!;
	uint level = 0;
	while (level + 1 < info.mips && math::max(info.width >> (level + 1), info.height >> (level + 1)) >= size) level++;
	ulong offset = info.header_size;
	for (uint m = 0; m < level; m++) offset += dds::mip_size(info.dxgi, info.width, info.height, m);
	uint w = math::max(1u, info.width >> level);
	uint h = math::max(1u, info.height >> level);
	if (offset > bytes.len) return TRUNCATED_TEXTURE~;
	return decode(info.dxgi, bytes[(sz)offset..], w, h, allocator);
}
