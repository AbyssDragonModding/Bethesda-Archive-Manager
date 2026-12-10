<*
 The icon of an executable, as RGBA pixels: what Explorer shows for the
 game's .exe, used as the game's icon in the explorer.

 Windows: the icon resource is loaded at the size asked for
 (PrivateExtractIconsW picks the closest image and scales it), then its
 colour and mask bitmaps are read back as 32-bit pixels. Old icons without
 alpha get it from their mask.
 Linux, macOS: the games are Windows programs there too, and the icon is
 read from the .exe file itself (pe_icon.c3); PNG images, which big icons
 are, go through `png`. Without an icon the caller shows the game's badge.
*>
module bam::platform;

excuse NO_ICON;

module bam::platform @feat(WIN32);

struct IconInfo @private
{
	CInt is_icon;
	uint hotspot_x;
	uint hotspot_y;
	void* mask;
	void* color;
}

struct BitmapInfoHeader @private
{
	uint size;
	int width;
	int height;
	ushort planes;
	ushort bit_count;
	uint compression;
	uint size_image;
	int x_pels_per_meter;
	int y_pels_per_meter;
	uint clr_used;
	uint clr_important;
}

struct BitmapInfo @private
{
	BitmapInfoHeader header;
	uint[256] colors;
}

extern fn uint private_extract_icons(WString file, CInt index, CInt cx, CInt cy, void** icons, uint* ids, uint count, uint flags) @cname("PrivateExtractIconsW");
extern fn CInt get_icon_info(void* icon, IconInfo* info) @cname("GetIconInfo");
extern fn CInt destroy_icon(void* icon) @cname("DestroyIcon");
extern fn void* get_dc(void* hwnd) @cname("GetDC");
extern fn CInt release_dc(void* hwnd, void* dc) @cname("ReleaseDC");
extern fn CInt get_di_bits(void* dc, void* bitmap, uint start, uint lines, void* bits, BitmapInfo* info, uint usage) @cname("GetDIBits");
extern fn CInt delete_object(void* object) @cname("DeleteObject");

<* Reads a bitmap as `size` × `size` top-down BGRA pixels. *>
fn bool read_bitmap(void* dc, void* bitmap, int size, char[] out) @private
{
	BitmapInfo bi;
	bi.header = { .size = (uint)BitmapInfoHeader::size, .width = size, .height = -size, .planes = 1, .bit_count = 32 };
	return get_di_bits(dc, bitmap, 0, (uint)size, out.ptr, &bi, 0) == size;
}

<* The icon of `exe` as `size` × `size` RGBA pixels (straight alpha). *>
fn char[]? exe_icon(String exe, int size, Allocator allocator, PngDecoder png = null)
{
	void* icon;
	uint id;
	@pool()
	{
		WString wide = exe.to_temp_wstring()!;
		if (private_extract_icons(wide, 0, size, size, &icon, &id, 1, 0) != 1 || !icon) return NO_ICON~;
	};
	defer destroy_icon(icon);
	IconInfo info;
	if (!get_icon_info(icon, &info)) return NO_ICON~;
	defer
	{
		if (info.color) delete_object(info.color);
		if (info.mask) delete_object(info.mask);
	}
	if (!info.color) return NO_ICON~;

	void* dc = get_dc(null);
	defer release_dc(null, dc);
	sz bytes = (sz)size * size * 4;
	char[] pixels = alloc::alloc_array(allocator, char, bytes);
	if (!read_bitmap(dc, info.color, size, pixels))
	{
		alloc::free(allocator, pixels.ptr);
		return NO_ICON~;
	}
	bool has_alpha = false;
	for (sz i = 3; i < bytes; i += 4)
	{
		if (pixels[i])
		{
			has_alpha = true;
			break;
		}
	}
	if (!has_alpha && info.mask)
	{
		// mask: white = transparent
		@pool()
		{
			char[] mask = mem::talloc_array(char, bytes);
			if (read_bitmap(dc, info.mask, size, mask))
			{
				for (sz i = 0; i < bytes; i += 4) pixels[i + 3] = mask[i] ? 0 : 255;
			}
			else
			{
				for (sz i = 3; i < bytes; i += 4) pixels[i] = 255;
			}
		};
	}
	// BGRA → RGBA
	for (sz i = 0; i < bytes; i += 4)
	{
		char b = pixels[i];
		pixels[i] = pixels[i + 2];
		pixels[i + 2] = b;
	}
	return pixels;
}

module bam::platform @feat(!WIN32);

fn char[]? exe_icon(String exe, int size, Allocator allocator, PngDecoder png = null) => pe_icon(exe, size, allocator, png);
