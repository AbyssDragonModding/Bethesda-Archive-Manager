<*
 DirectDraw Surface headers: parsing (when packing BA2 textures) and
 rebuilding (when extracting BA2 DX10 textures).
*>
module bam::formats::dds;
import std::math;
import bam::formats::bin;

excuse NOT_A_DDS, UNSUPPORTED_DDS;

const uint DDS_MAGIC = 0x20534444; // "DDS "
const sz LEGACY_HEADER = 128;
const sz DX10_HEADER = 148;

// DXGI formats used by Bethesda games
const char DXGI_R32G32B32A32_FLOAT = 2;
const char DXGI_R16G16B16A16_FLOAT = 10;
const char DXGI_R10G10B10A2_UNORM = 24;
const char DXGI_R8G8B8A8_UNORM = 28;
const char DXGI_R8G8B8A8_UNORM_SRGB = 29;
const char DXGI_R16G16_UNORM = 35;
const char DXGI_R8G8_UNORM = 49;
const char DXGI_R16_FLOAT = 54;
const char DXGI_R8_UNORM = 61;
const char DXGI_A8_UNORM = 65;
const char DXGI_BC1_UNORM = 71;
const char DXGI_BC1_UNORM_SRGB = 72;
const char DXGI_BC2_UNORM = 74;
const char DXGI_BC2_UNORM_SRGB = 75;
const char DXGI_BC3_UNORM = 77;
const char DXGI_BC3_UNORM_SRGB = 78;
const char DXGI_BC4_UNORM = 80;
const char DXGI_BC4_SNORM = 81;
const char DXGI_BC5_UNORM = 83;
const char DXGI_BC5_SNORM = 84;
const char DXGI_B5G6R5_UNORM = 85;
const char DXGI_B5G5R5A1_UNORM = 86;
const char DXGI_B8G8R8A8_UNORM = 87;
const char DXGI_B8G8R8X8_UNORM = 88;
const char DXGI_B8G8R8A8_UNORM_SRGB = 91;
const char DXGI_BC6H_UF16 = 95;
const char DXGI_BC6H_SF16 = 96;
const char DXGI_BC7_UNORM = 98;
const char DXGI_BC7_UNORM_SRGB = 99;

struct DdsInfo
{
	uint width;
	uint height;
	uint mips;
	char dxgi;
	bool cubemap;
	uint header_size;  // bytes before the pixel data in the .dds file
}

macro uint fourcc(String $s) => (uint)$s[0] | (uint)$s[1] << 8 | (uint)$s[2] << 16 | (uint)$s[3] << 24;

<* Bytes per 4x4 block for block-compressed formats, 0 for the others. *>
fn uint block_bytes(char dxgi)
{
	switch (dxgi)
	{
		case DXGI_BC1_UNORM:
		case DXGI_BC1_UNORM_SRGB:
		case DXGI_BC4_UNORM:
		case DXGI_BC4_SNORM:
			return 8;
		case DXGI_BC2_UNORM:
		case DXGI_BC2_UNORM_SRGB:
		case DXGI_BC3_UNORM:
		case DXGI_BC3_UNORM_SRGB:
		case DXGI_BC5_UNORM:
		case DXGI_BC5_SNORM:
		case DXGI_BC6H_UF16:
		case DXGI_BC6H_SF16:
		case DXGI_BC7_UNORM:
		case DXGI_BC7_UNORM_SRGB:
			return 16;
		default:
			return 0;
	}
}

fn uint bits_per_pixel(char dxgi)
{
	switch (dxgi)
	{
		case DXGI_R32G32B32A32_FLOAT: return 128;
		case DXGI_R16G16B16A16_FLOAT: return 64;
		case DXGI_R8_UNORM:
		case DXGI_A8_UNORM: return 8;
		case DXGI_R8G8_UNORM:
		case DXGI_R16_FLOAT:
		case DXGI_B5G6R5_UNORM:
		case DXGI_B5G5R5A1_UNORM: return 16;
		default: return 32;
	}
}

<* Size in bytes of one mip level of one face. *>
fn ulong mip_size(char dxgi, uint width, uint height, uint level)
{
	ulong w = math::max(1u, width >> level);
	ulong h = math::max(1u, height >> level);
	uint bb = block_bytes(dxgi);
	if (bb) return math::max(1ul, (w + 3) / 4) * math::max(1ul, (h + 3) / 4) * bb;
	return (w * bits_per_pixel(dxgi) + 7) / 8 * h;
}

fn ulong surface_size(DdsInfo* info)
{
	ulong total = 0;
	for (uint m = 0; m < info.mips; m++) total += mip_size(info.dxgi, info.width, info.height, m);
	return total * (info.cubemap ? 6ul : 1ul);
}

fn String format_name(char dxgi)
{
	switch (dxgi)
	{
		case DXGI_BC1_UNORM: return "BC1";
		case DXGI_BC1_UNORM_SRGB: return "BC1 sRGB";
		case DXGI_BC2_UNORM: return "BC2";
		case DXGI_BC3_UNORM: return "BC3";
		case DXGI_BC3_UNORM_SRGB: return "BC3 sRGB";
		case DXGI_BC4_UNORM: return "BC4";
		case DXGI_BC4_SNORM: return "BC4 SNorm";
		case DXGI_BC2_UNORM_SRGB: return "BC2 sRGB";
		case DXGI_BC5_UNORM: return "BC5";
		case DXGI_BC5_SNORM: return "BC5 SNorm";
		case DXGI_BC6H_UF16: return "BC6H";
		case DXGI_BC7_UNORM: return "BC7";
		case DXGI_BC7_UNORM_SRGB: return "BC7 sRGB";
		case DXGI_B8G8R8A8_UNORM: return "BGRA8";
		case DXGI_B8G8R8X8_UNORM: return "BGRX8";
		case DXGI_B8G8R8A8_UNORM_SRGB: return "BGRA8 sRGB";
		case DXGI_B5G6R5_UNORM: return "B5G6R5";
		case DXGI_A8_UNORM: return "A8";
		case DXGI_R8G8B8A8_UNORM: return "RGBA8";
		case DXGI_R8G8B8A8_UNORM_SRGB: return "RGBA8 sRGB";
		case DXGI_R8_UNORM: return "R8";
		case DXGI_R8G8_UNORM: return "RG8";
		default: return "DXGI";
	}
}

<* Reads the header of a .dds file. *>
fn DdsInfo? parse(char[] data)
{
	if (data.len < LEGACY_HEADER) return NOT_A_DDS~;
	if (bin::read_u32_at(data, 0) != DDS_MAGIC || bin::read_u32_at(data, 4) != 124) return NOT_A_DDS~;
	DdsInfo info;
	info.height = bin::read_u32_at(data, 12);
	info.width = bin::read_u32_at(data, 16);
	info.mips = math::max(1u, bin::read_u32_at(data, 28));
	uint pf_flags = bin::read_u32_at(data, 80);
	uint four = bin::read_u32_at(data, 84);
	uint bit_count = bin::read_u32_at(data, 88);
	uint r_mask = bin::read_u32_at(data, 92);
	uint a_mask = bin::read_u32_at(data, 104);
	uint caps2 = bin::read_u32_at(data, 112);
	info.cubemap = (caps2 & 0x200) != 0;
	info.header_size = (uint)LEGACY_HEADER;
	if (pf_flags & 0x4)
	{
		switch (four)
		{
			case fourcc("DXT1"): info.dxgi = DXGI_BC1_UNORM;
			case fourcc("DXT2"):
			case fourcc("DXT3"): info.dxgi = DXGI_BC2_UNORM;
			case fourcc("DXT4"):
			case fourcc("DXT5"): info.dxgi = DXGI_BC3_UNORM;
			case fourcc("ATI1"):
			case fourcc("BC4U"): info.dxgi = DXGI_BC4_UNORM;
			case fourcc("BC4S"): info.dxgi = DXGI_BC4_SNORM;
			case fourcc("ATI2"):
			case fourcc("BC5U"): info.dxgi = DXGI_BC5_UNORM;
			case fourcc("BC5S"): info.dxgi = DXGI_BC5_SNORM;
			case fourcc("DX10"):
				if (data.len < DX10_HEADER) return NOT_A_DDS~;
				uint fmt = bin::read_u32_at(data, 128);
				if (fmt > 255) return UNSUPPORTED_DDS~;
				info.dxgi = (char)fmt;
				if (bin::read_u32_at(data, 136) & 0x4) info.cubemap = true;
				info.header_size = (uint)DX10_HEADER;
			default:
				return UNSUPPORTED_DDS~;
		}
	}
	else if (pf_flags & 0x40)
	{
		switch
		{
			case bit_count == 32 && r_mask == 0x00FF0000: info.dxgi = a_mask ? DXGI_B8G8R8A8_UNORM : DXGI_B8G8R8X8_UNORM;
			case bit_count == 32 && r_mask == 0x000000FF: info.dxgi = DXGI_R8G8B8A8_UNORM;
			case bit_count == 16 && r_mask == 0xF800: info.dxgi = DXGI_B5G6R5_UNORM;
			default: return UNSUPPORTED_DDS~;
		}
	}
	else if (pf_flags & 0x20000)
	{
		info.dxgi = bit_count == 16 ? DXGI_R8G8_UNORM : DXGI_R8_UNORM;
	}
	else if (pf_flags & 0x2)
	{
		info.dxgi = DXGI_A8_UNORM;
	}
	else
	{
		return UNSUPPORTED_DDS~;
	}
	return info;
}

<* Size of the header build() writes for this texture. *>
fn uint header_size_for(char dxgi)
{
	switch (dxgi)
	{
		case DXGI_BC1_UNORM:
		case DXGI_BC2_UNORM:
		case DXGI_BC3_UNORM:
		case DXGI_BC4_UNORM:
		case DXGI_BC5_UNORM:
		case DXGI_B8G8R8A8_UNORM:
		case DXGI_B8G8R8X8_UNORM:
		case DXGI_R8G8B8A8_UNORM:
		case DXGI_B5G6R5_UNORM:
		case DXGI_R8_UNORM:
			return (uint)LEGACY_HEADER;
		default:
			return (uint)DX10_HEADER;
	}
}

<*
 Writes a DDS header for the texture into `out` (at least 148 bytes).
 Legacy headers are written where a legacy format exists, for the widest tool support.
 Returns the size written.
*>
fn uint build(DdsInfo* info, char[] out)
{
	uint size = header_size_for(info.dxgi);
	out[:size] = 0;
	bin::put_u32(out, 0, DDS_MAGIC);
	bin::put_u32(out, 4, 124);
	uint bb = block_bytes(info.dxgi);
	uint flags = 0x1 | 0x2 | 0x4 | 0x1000 | 0x20000 | (bb ? 0x80000 : 0x8);
	bin::put_u32(out, 8, flags);
	bin::put_u32(out, 12, info.height);
	bin::put_u32(out, 16, info.width);
	uint pitch = bb ? (uint)mip_size(info.dxgi, info.width, info.height, 0) : (info.width * bits_per_pixel(info.dxgi) + 7) / 8;
	bin::put_u32(out, 20, pitch);
	bin::put_u32(out, 28, info.mips);
	// pixel format at 76
	bin::put_u32(out, 76, 32);
	uint caps = 0x1000 | (info.mips > 1 ? 0x400008 : 0) | (info.cubemap ? 0x8 : 0);
	bin::put_u32(out, 108, caps);
	if (info.cubemap) bin::put_u32(out, 112, 0xFE00);
	switch (info.dxgi)
	{
		case DXGI_BC1_UNORM: set_fourcc(out, fourcc("DXT1"));
		case DXGI_BC2_UNORM: set_fourcc(out, fourcc("DXT3"));
		case DXGI_BC3_UNORM: set_fourcc(out, fourcc("DXT5"));
		case DXGI_BC4_UNORM: set_fourcc(out, fourcc("ATI1"));
		case DXGI_BC5_UNORM: set_fourcc(out, fourcc("ATI2"));
		case DXGI_B8G8R8A8_UNORM: set_rgb(out, 32, 0x00FF0000, 0x0000FF00, 0x000000FF, 0xFF000000);
		case DXGI_B8G8R8X8_UNORM: set_rgb(out, 32, 0x00FF0000, 0x0000FF00, 0x000000FF, 0);
		case DXGI_R8G8B8A8_UNORM: set_rgb(out, 32, 0x000000FF, 0x0000FF00, 0x00FF0000, 0xFF000000);
		case DXGI_B5G6R5_UNORM: set_rgb(out, 16, 0xF800, 0x07E0, 0x001F, 0);
		case DXGI_R8_UNORM:
			bin::put_u32(out, 80, 0x20000);
			bin::put_u32(out, 88, 8);
			bin::put_u32(out, 92, 0xFF);
		default:
			set_fourcc(out, fourcc("DX10"));
			bin::put_u32(out, 128, info.dxgi);
			bin::put_u32(out, 132, 3); // TEXTURE2D
			bin::put_u32(out, 136, info.cubemap ? 0x4 : 0);
			bin::put_u32(out, 140, 1);
	}
	return size;
}

fn void set_fourcc(char[] out, uint code) @private
{
	bin::put_u32(out, 80, 0x4);
	bin::put_u32(out, 84, code);
}

fn void set_rgb(char[] out, uint bits, uint r, uint g, uint b, uint a) @private
{
	bin::put_u32(out, 80, 0x40 | (a ? 0x1 : 0));
	bin::put_u32(out, 88, bits);
	bin::put_u32(out, 92, r);
	bin::put_u32(out, 96, g);
	bin::put_u32(out, 100, b);
	bin::put_u32(out, 104, a);
}
