<*
 The icon of a Windows executable read from the file itself, without
 Windows: on Linux and macOS the games are still Windows programs (run by
 Proton, Wine or CrossOver), and their .exe holds the icon Explorer would
 show.

 A PE file keeps its resources in a tree (type › name › language). The
 RT_GROUP_ICON resource lists the icon's images by size; each image is an
 RT_ICON resource, either a PNG (the large ones) or a DIB: a BITMAPINFOHEADER,
 a palette for 8 bits or less, the colour rows bottom-up, then a 1-bit
 transparency mask. Only the resource section is read, not the whole exe
 (Starfield.exe is over 100 MB).
*>
module bam::platform;
import std::io, std::io::file, std::math;

const uint RT_ICON @private = 3;
const uint RT_GROUP_ICON @private = 14;

<* One image of an icon: its bytes (a PNG or a DIB) and its size in pixels. *>
struct IconImage
{
	char[] data;
	bool png;
	int width;
}

<* Decodes a PNG into `width` × `height` RGBA pixels (`allocator`); a hook, so this module needs no PNG reader. *>
alias PngDecoder = fn char[]?(char[] png, int* width, int* height, Allocator allocator);

fn ushort le16(char[] b, usz at) @private => at + 2 <= b.len ? (ushort)(b[at] | (ushort)b[at + 1] << 8) : 0;
fn uint le32(char[] b, usz at) @private => at + 4 <= b.len ? (uint)b[at] | (uint)b[at + 1] << 8 | (uint)b[at + 2] << 16 | (uint)b[at + 3] << 24 : 0;

<* The resource section of a PE file: its bytes, the address it is loaded at, and the resource tree's address. *>
struct PeResources
{
	char[] data;
	uint section_rva;
	uint root_rva;
}

<* Reads the resource section of the PE file `exe` (`allocator`); NO_ICON when it has none or isn't a PE file. *>
fn PeResources? read_pe_resources(String exe, Allocator allocator)
{
	File f = file::open(exe, "rb")!;
	defer (void)f.close();
	char[4096] head;
	usz got = (usz)f.read(&head)!;
	char[] h = head[:got];
	if (got < 64 || h[0] != 'M' || h[1] != 'Z') return NO_ICON~;
	usz pe = le32(h, 0x3C);
	if (pe + 24 > got || le32(h, pe) != 0x0000_4550) return NO_ICON~;   // "PE\0\0"
	usz sections = le16(h, pe + 6);
	usz opt_size = le16(h, pe + 20);
	usz opt = pe + 24;
	usz dirs;
	switch (le16(h, opt))
	{
		case 0x10B: dirs = opt + 96;    // PE32
		case 0x20B: dirs = opt + 112;   // PE32+
		default: return NO_ICON~;
	}
	uint res_rva = le32(h, dirs + 2 * 8);   // data directory 2: resources
	if (!res_rva) return NO_ICON~;
	usz table = opt + opt_size;
	for (usz i = 0; i < sections; i++)
	{
		usz s = table + i * 40;
		if (s + 40 > got) break;
		uint vsize = le32(h, s + 8);
		uint va = le32(h, s + 12);
		uint raw_size = le32(h, s + 16);
		uint raw_at = le32(h, s + 20);
		uint span = math::max(vsize, raw_size);
		if (res_rva < va || res_rva >= va + span) continue;
		if (raw_size == 0 || raw_size > 64 << 20) return NO_ICON~;
		char[] data = alloc::alloc_array(allocator, char, raw_size);
		f.seek((long)raw_at)!;
		usz n = (usz)f.read(data)!;
		return { data[:n], va, res_rva };
	}
	return NO_ICON~;
}

const uint SUBDIR @private = 0x8000_0000;
const uint LANG_EN_US @private = 1033;

<* The data of the resource of `type` and `id` (any_id: the first), in English or else its first language: a slice of `self.data`. *>
fn char[]? PeResources.find(&self, uint type, uint id, bool any_id) @private
{
	if (self.root_rva < self.section_rva) return NO_ICON~;
	usz root = (usz)(self.root_rva - self.section_rva);
	uint types = self.lookup(0, type, false)!;
	if (!(types & SUBDIR)) return NO_ICON~;
	uint names = self.lookup(types & ~SUBDIR, id, any_id)!;
	if (!(names & SUBDIR)) return NO_ICON~;
	// English (US), as Windows here shows it: games keep a leftover template
	// icon under "user default" (1024) beside their own (Skyrim SE, Fallout 4)
	uint? english = self.lookup(names & ~SUBDIR, LANG_EN_US, false);
	uint leaf = english ?? self.lookup(names & ~SUBDIR, 0, true)!;
	if (leaf & SUBDIR) return NO_ICON~;
	uint data_rva = le32(self.data, root + leaf);
	uint size = le32(self.data, root + leaf + 4);
	if (data_rva < self.section_rva) return NO_ICON~;
	usz off = (usz)(data_rva - self.section_rva);
	if (off + size > self.data.len) return NO_ICON~;
	return self.data[off:size];
}

<*
 In the directory at `dir` (offsets are from the tree's root), the entry
 with the numeric `id` (`first`: the first entry). Returns its target: a
 subdirectory's offset with SUBDIR set, else a data entry's offset.
*>
fn uint? PeResources.lookup(&self, uint dir, uint id, bool first) @private
{
	usz at = (usz)(self.root_rva - self.section_rva) + dir;
	usz count = (usz)le16(self.data, at + 12) + le16(self.data, at + 14);
	for (usz i = 0; i < count; i++)
	{
		usz e = at + 16 + i * 8;
		if (e + 8 > self.data.len) break;
		uint name = le32(self.data, e);
		if (!first && ((name & SUBDIR) || name != id)) continue;   // SUBDIR on a name: a string name
		return le32(self.data, e + 4);
	}
	return NO_ICON~;
}

<*
 The image of the executable's first icon that fits `size` best, as
 Windows picks it: the closest in size (the bigger of two as close), then
 the most colours. It matters: games draw their icon anew for some sizes
 (Skyrim's 256-pixel one isn't its 48-pixel one scaled). DIBs only when
 `dib_only` (no PNG reader at hand).
*>
fn IconImage? PeResources.icon_image(&self, int size, bool dib_only)
{
	char[] group = self.find(RT_GROUP_ICON, 0, true)!;
	usz count = le16(group, 4);
	int best = -1;
	int best_width;
	int best_bits;
	for (usz i = 0; i < count; i++)
	{
		usz e = 6 + i * 14;
		if (e + 14 > group.len) break;
		int w = group[e] ? group[e] : 256;
		int bits = le16(group, e + 6);
		uint id = le16(group, e + 12);
		if (dib_only)
		{
			char[]? img = self.find(RT_ICON, id, false);
			if (catch img) continue;
			if (is_png(img)) continue;
		}
		bool better;
		if (best < 0)
		{
			better = true;
		}
		else if (w == best_width)
		{
			better = bits > best_bits;
		}
		else
		{
			int d = math::abs(w - size);
			int best_d = math::abs(best_width - size);
			better = d < best_d || (d == best_d && w > best_width);
		}
		if (!better) continue;
		best = (int)i;
		best_width = w;
		best_bits = bits;
	}
	if (best < 0) return NO_ICON~;
	uint id = le16(group, 6 + (usz)best * 14 + 12);
	char[] img = self.find(RT_ICON, id, false)!;
	return { img, is_png(img), best_width };
}

fn bool is_png(char[] b) @private => b.len >= 8 && b[0] == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G';

<* A DIB icon image as RGBA pixels, straight alpha (`allocator`); its size in `width` / `height`. *>
fn char[]? decode_dib_icon(char[] dib, int* width, int* height, Allocator allocator)
{
	usz header = le32(dib, 0);
	int iw = (int)le32(dib, 4);
	int ih = (int)le32(dib, 8) / 2;   // the colour rows and the mask
	usz bits = le16(dib, 14);
	if (header < 40 || le32(dib, 16) != 0) return NO_ICON~;   // BI_RGB only
	if (iw <= 0 || ih <= 0 || iw > 1024 || ih > 1024) return NO_ICON~;
	if (bits != 1 && bits != 4 && bits != 8 && bits != 24 && bits != 32) return NO_ICON~;
	usz w = (usz)iw;
	usz h = (usz)ih;
	usz colors = 0;
	if (bits <= 8)
	{
		colors = le32(dib, 32);
		if (!colors || colors > 256) colors = (usz)1 << bits;
	}
	usz pixels_at = header + colors * 4;
	usz stride = ((w * bits + 31) / 32) * 4;
	usz mask_at = pixels_at + stride * h;
	usz mask_stride = ((w + 31) / 32) * 4;
	if (mask_at > dib.len) return NO_ICON~;
	bool has_mask = mask_at + mask_stride * h <= dib.len;
	char[] out = alloc::alloc_array(allocator, char, (sz)(w * h * 4));
	bool any_alpha;
	for (usz y = 0; y < h; y++)
	{
		usz row = pixels_at + (h - 1 - y) * stride;   // bottom-up
		for (usz x = 0; x < w; x++)
		{
			char r;
			char g;
			char b;
			char a = 255;
			switch (bits)
			{
				case 32:
					usz p = row + x * 4;
					b = dib[p];
					g = dib[p + 1];
					r = dib[p + 2];
					a = dib[p + 3];
					if (a) any_alpha = true;
				case 24:
					usz p = row + x * 3;
					b = dib[p];
					g = dib[p + 1];
					r = dib[p + 2];
				default:
					usz bit = x * bits;
					usz index = (usz)(dib[row + bit / 8] >> (8 - bits - bit % 8)) & (((usz)1 << bits) - 1);
					usz c = header + (index < colors ? index : 0) * 4;
					b = dib[c];
					g = dib[c + 1];
					r = dib[c + 2];
			}
			usz o = (y * w + x) * 4;
			out[o] = r;
			out[o + 1] = g;
			out[o + 2] = b;
			out[o + 3] = a;
		}
	}
	// without alpha of its own (old icons, or 32-bit ones left at 0), the mask says what shows
	if (bits != 32 || !any_alpha)
	{
		for (usz y = 0; y < h; y++)
		{
			usz row = mask_at + (h - 1 - y) * mask_stride;
			for (usz x = 0; x < w; x++)
			{
				bool hidden = has_mask && ((dib[row + x / 8] >> (7 - x % 8)) & 1) != 0;
				out[(y * w + x) * 4 + 3] = hidden ? 0 : 255;
			}
		}
	}
	*width = iw;
	*height = ih;
	return out;
}

<* RGBA pixels resized to `size` × `size` (`allocator`): each pixel averages the source pixels it covers, weighted by alpha. *>
fn char[] fit_rgba(char[] src, int src_w, int src_h, int out_size, Allocator allocator)
{
	usz w = (usz)src_w;
	usz h = (usz)src_h;
	usz size = (usz)out_size;
	char[] out = alloc::new_array(allocator, char, (sz)(size * size * 4));   // zeroed: clear pixels stay black
	for (usz y = 0; y < size; y++)
	{
		usz y0 = y * h / size;
		usz y1 = math::max(y0 + 1, (y + 1) * h / size);
		for (usz x = 0; x < size; x++)
		{
			usz x0 = x * w / size;
			usz x1 = math::max(x0 + 1, (x + 1) * w / size);
			double r;
			double g;
			double b;
			double a;
			double n;
			for (usz sy = y0; sy < y1; sy++)
			{
				for (usz sx = x0; sx < x1; sx++)
				{
					usz p = (sy * w + sx) * 4;
					double al = src[p + 3];
					r += src[p] * al;
					g += src[p + 1] * al;
					b += src[p + 2] * al;
					a += al;
					n += 1;
				}
			}
			usz o = (y * size + x) * 4;
			if (a > 0)
			{
				out[o] = (char)(r / a + 0.5);
				out[o + 1] = (char)(g / a + 0.5);
				out[o + 2] = (char)(b / a + 0.5);
			}
			out[o + 3] = (char)(a / n + 0.5);
		}
	}
	return out;
}

<* The icon of the PE file `exe` as `size` × `size` RGBA pixels (`allocator`); PNG images only through `png`. *>
fn char[]? pe_icon(String exe, int size, Allocator allocator, PngDecoder png = null)
{
	@pool()
	{
		PeResources res = read_pe_resources(exe, tmem)!;
		IconImage img = res.icon_image(size, png == null)!;
		int w, h;
		char[] rgba;
		if (img.png)
		{
			rgba = png(img.data, &w, &h, tmem)!;
		}
		else
		{
			rgba = decode_dib_icon(img.data, &w, &h, tmem)!;
		}
		if (w <= 0 || h <= 0 || rgba.len < (usz)w * (usz)h * 4) return NO_ICON~;
		return fit_rgba(rgba, w, h, size, allocator);
	};
}
