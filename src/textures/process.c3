<*
 One texture through the settings: classify it, then downscale, rebuild the
 mipmaps and compress it to the format of its rule.

 Nothing is decoded when nothing has to change: a texture already in the
 right format and size is kept byte for byte, a mipmap strip only drops
 levels, and an sRGB flag change only rewrites the header.
*>
module bam::textures;
import std::math, std::collections::list;
import bam::formats::dds, bam::formats::bin, bam::upscale, bam::core::threading;

enum Outcome : char
{
	CONVERTED,
	UNCHANGED,
	SKIPPED,   // a format or layout this cannot rebuild (kept as it is)
}

struct Processed
{
	Outcome outcome;
	MapKind kind;
	char[] data;          // CONVERTED: the new .dds
	String reason;        // SKIPPED (a constant)
	char dxgi;            // the source format
}

<* The size after a downscale by 2^shift, kept a multiple of 4 for block formats. *>
fn uint scaled(uint size, int shift)
{
	if (!shift) return size;
	uint s = math::max(1u, size >> shift);
	if (s >= 4) s = (s + 2) / 4 * 4;
	return s;
}

<* Processes one .dds file (its bytes) stored at `path` in the archive; a `tag` set by hand overrides what the name says. *>
fn Processed? process(String path, char[] file, TextureSettings* s, Allocator allocator, TexTag tag = AUTO, Batch* cancel = null)
{
	TexTag type = effective_tag(path, tag);
	Processed r = { .kind = type.kind() };
	DdsInfo? parsed = dds::parse(file);
	if (catch parsed)
	{
		r.outcome = SKIPPED;
		r.reason = "not a DDS texture this can read";
		return r;
	}
	DdsInfo info = parsed;
	r.dxgi = info.dxgi;
	uint caps2 = bin::read_u32_at(file, 112);
	bool volume = (caps2 & 0x200000) != 0;
	if (info.header_size == dds::DX10_HEADER)
	{
		volume = volume || bin::read_u32_at(file, 132) == 4;
		if (bin::read_u32_at(file, 140) > 1)
		{
			r.outcome = SKIPPED;
			r.reason = "texture arrays are kept as they are";
			return r;
		}
	}
	if (volume)
	{
		r.outcome = SKIPPED;
		r.reason = "volume textures are kept as they are";
		return r;
	}
	if (!can_decode(info.dxgi))
	{
		r.outcome = SKIPPED;
		r.reason = "a format this cannot decode";
		return r;
	}
	uint faces = info.cubemap ? 6 : 1;
	ulong face_size = 0;
	for (uint m = 0; m < info.mips; m++) face_size += dds::mip_size(info.dxgi, info.width, info.height, m);
	if ((ulong)file.len < info.header_size + face_size * faces) return TRUNCATED_TEXTURE~;
	char[] body = file[info.header_size..];

	@pool()
	{
		// alpha decides between the rules with and without it
		bool alpha = false;
		if (format_has_alpha(info.dxgi))
		{
			for (uint f = 0; f < faces && !alpha; f++)
			{
				Image img = decode(info.dxgi, body[(sz)(face_size * f)..], info.width, info.height, tmem)!;
				alpha = img.has_alpha();
			}
		}
		r.kind = with_alpha(r.kind, alpha);
		Rule rule = s.rules[r.kind.ordinal];

		char out_dxgi = info.dxgi;
		if (rule.format != KEEP)
		{
			// the game's own UI textures are UNORM even where its colour maps are sRGB
			out_dxgi = rule.format.dxgi(rule.srgb && s.write_srgb && r.kind != UI);
		}
		else if (!can_encode(info.dxgi) && (s.downscale || s.ai.on || rule.mips != (info.mips > 1)))
		{
			// a format this cannot write: the nearest one that keeps alpha
			out_dxgi = alpha ? dds::DXGI_BC7_UNORM : dds::DXGI_BC1_UNORM;
		}
		int shift = r.kind == UI && !s.downscale_ui ? 0 : s.downscale;
		uint w = scaled(info.width, shift);
		uint h = scaled(info.height, shift);
		// AI upscale (bam::upscale, on the GPU): instead of a downscale
		if (s.ai.on)
		{
			w = info.width * s.ai.factor();
			h = info.height * s.ai.factor();
		}
		// a downscaled texture always gets a fresh mip chain, whatever its rule says
		bool resized = w != info.width || h != info.height;
		uint levels = rule.mips || resized ? full_mip_count(w, h) : 1;

		// as CAO: a block-compressed texture the game reads, at its size, with a full mip chain, goes in as it is
		if (s.keep_compatible && !resized && game_reads(s.game, info.dxgi) && (!rule.mips || info.mips == levels))
		{
			bool srgb_now = base_format(info.dxgi) != info.dxgi;
			bool srgb_wanted = rule.srgb && s.write_srgb && r.kind != UI;
			if (rule.format == KEEP || !s.write_srgb || srgb_now == srgb_wanted)
			{
				r.outcome = UNCHANGED;
				return r;
			}
		}

		// cheap paths: same size and pixel format
		if (w == info.width && h == info.height && base_format(out_dxgi) == base_format(info.dxgi))
		{
			bool keep_mips = rule.mips && info.mips > 1;
			if (keep_mips || (!rule.mips && info.mips == 1))
			{
				if (out_dxgi == info.dxgi)
				{
					r.outcome = UNCHANGED;
					return r;
				}
				r.data = with_header(info.width, info.height, info.mips, out_dxgi, info.cubemap, body[:(sz)(face_size * faces)], allocator);
				r.outcome = CONVERTED;
				return r;
			}
			if (!rule.mips)
			{
				// drop the mipmaps: the first level of every face
				ulong top = dds::mip_size(info.dxgi, info.width, info.height, 0);
				List{char} data;
				data.init(tmem);
				for (uint f = 0; f < faces; f++) data.push_all(body[(sz)(face_size * f):(sz)top]);
				r.data = with_header(info.width, info.height, 1, out_dxgi, info.cubemap, data.array_view(), allocator);
				r.outcome = CONVERTED;
				return r;
			}
		}

		ResampleOptions opt = {
			.filter = s.filter,
			.srgb = rule.srgb,
			.weighted_alpha = alpha && !s.separate_alpha,
			.renormalize = r.kind == NORMAL || r.kind == NORMAL_ALPHA,
		};
		List{char} data;
		data.init(tmem);
		for (uint f = 0; f < faces; f++)
		{
			Image level = decode(info.dxgi, body[(sz)(face_size * f)..], info.width, info.height, tmem)!;
			if (s.ai.on)
			{
				level = upscale::upscale_image(&level, type, &s.ai, tmem, cancel)!;
			}
			else if (w != info.width || h != info.height)
			{
				ResampleOptions down = opt;
				down.filter = s.downscale_filter;
				level = resample(&level, w, h, &down, tmem);
			}
			for (uint m = 0; m < levels; m++)
			{
				if (m > 0)
				{
					level = resample(&level, math::max(1u, level.width / 2), math::max(1u, level.height / 2), &opt, tmem);
				}
				encode(&level, out_dxgi, &data);
			}
		}
		r.data = with_header(w, h, levels, out_dxgi, info.cubemap, data.array_view(), allocator);
		r.outcome = CONVERTED;
		return r;
	};
}

fn char[] with_header(uint w, uint h, uint mips, char dxgi, bool cubemap, char[] body, Allocator allocator)
{
	DdsInfo out = { .width = w, .height = h, .mips = mips, .dxgi = dxgi, .cubemap = cubemap };
	char[dds::DX10_HEADER] head;
	uint n = dds::build(&out, &head);
	char[] all = alloc::alloc_array(allocator, char, n + body.len);
	all[:n] = head[:n];
	all[n..] = body[..];
	return all;
}
