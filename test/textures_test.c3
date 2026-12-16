module bam_textures_tests;
import std::math;
import bam::textures, bam::formats::dds;

fn void classify_by_name_and_folder() @test
{
	assert(textures::classify("textures\\armor\\iron.dds") == DIFFUSE);
	assert(textures::classify("textures\\armor\\iron_d.dds") == DIFFUSE, "unknown suffix: diffuse");
	assert(textures::classify("textures\\armor\\iron_n.dds") == NORMAL);
	assert(textures::classify("textures\\ships\\hull_normal.dds") == NORMAL);
	assert(textures::classify("textures\\actors\\head_msn.dds") == OTHER, "model-space normals need z");
	assert(textures::classify("textures\\ships\\hull_rough.dds") == PBR);
	assert(textures::classify("textures\\ships\\hull_ao.dds") == PBR);
	assert(textures::classify("textures\\landscape\\dirt_p.dds") == PBR);
	assert(textures::classify("textures\\armor\\iron_g.dds") == OTHER);
	assert(textures::classify("textures\\interface\\icons\\sword.dds") == UI);
	assert(textures::classify("Textures\\Interface\\Map.dds") == UI, "case-insensitive");
	assert(textures::tag_from_name("textures\\armor\\iron.dds") == AUTO, "no suffix: the name does not tell");
	assert(textures::tag_from_name("textures\\armor\\iron_x.dds") == AUTO);
	assert(textures::tag_from_name("textures\\ships\\hull_metal.dds") == METALLIC);
	assert(textures::tag_from_name("textures\\ships\\hull_color.dds") == ALBEDO);
	assert(textures::tag_from_name("textures\\armor\\iron_S.dds") == SPECULAR, "case-insensitive");
	assert(textures::tag_from_name("textures\\armor\\iron_gloss.dds") == GLOSSINESS);
	assert(textures::tag_from_name("textures\\interface\\map.dds") == UI);
	assert(textures::effective_tag("textures\\armor\\iron.dds", NORMAL) == NORMAL, "a tag overrides the name");
	assert(textures::effective_tag("textures\\armor\\iron_n.dds", AUTO) == NORMAL);
	assert(TexTag.GLOSSINESS.kind() == PBR && TexTag.MODEL_NORMAL.kind() == OTHER && TexTag.ALBEDO.kind() == DIFFUSE);
	foreach (t : TexTag::values) assert(textures::tag_from_key(t.key())!! == t, "every tag is saved and read back");
	assert(textures::with_alpha(DIFFUSE, true) == DIFFUSE_ALPHA);
	assert(textures::with_alpha(NORMAL, true) == NORMAL_ALPHA);
	assert(textures::with_alpha(PBR, true) == PBR);
}

fn void presets_follow_the_renderer() @test
{
	TextureSettings modern = textures::defaults_for(SKYRIM_SE);
	assert(modern.rules[MapKind.DIFFUSE.ordinal].format == BC1);
	assert(modern.rules[MapKind.DIFFUSE_ALPHA.ordinal].format == BC7);
	assert(modern.rules[MapKind.NORMAL.ordinal].format == BC5 && !modern.rules[MapKind.NORMAL.ordinal].srgb);
	assert(modern.rules[MapKind.PBR.ordinal].format == BC4);
	assert(modern.rules[MapKind.UI.ordinal].format == BC7 && !modern.rules[MapKind.UI.ordinal].mips);
	assert(modern.filter == MITCHELL && modern.separate_alpha);
	TextureSettings old = textures::defaults_for(FALLOUT_NV);
	assert(old.rules[MapKind.DIFFUSE_ALPHA.ordinal].format == BC3);
	assert(old.rules[MapKind.PBR.ordinal].format == BC1);
	assert(old.rules[MapKind.UI.ordinal].format != BC7, "DirectX 9 has no BC7");
	assert(textures::defaults_for(STARFIELD).rules[MapKind.NORMAL.ordinal].format == BC5_SIGNED);
}

fn void sizes_and_mips() @test
{
	assert(textures::scaled(2048, 1) == 1024);
	assert(textures::scaled(1000, 1) == 500);
	assert(textures::scaled(1002, 1) == 500, "multiple of 4");
	assert(textures::scaled(8, 3) == 1);
	assert(textures::full_mip_count(2048, 1024) == 12);
	assert(textures::full_mip_count(1, 1) == 1);
}

<* A smooth RGBA block: one ramp through the 16 pixels, alpha running the other way. *>
fn void gradient_block(char[64]* px)
{
	for (int i = 0; i < 16; i++)
	{
		(*px)[i * 4] = (char)(40 + i * 6);
		(*px)[i * 4 + 1] = (char)(90 + i * 4);
		(*px)[i * 4 + 2] = (char)(200 - i * 5);
		(*px)[i * 4 + 3] = (char)(255 - i * 9);
	}
}

fn int max_error(char[64]* a, char[64]* b, int channels)
{
	int worst = 0;
	for (int i = 0; i < 16; i++)
	{
		for (int c = 0; c < channels; c++) worst = math::max(worst, math::abs((int)(*a)[i * 4 + c] - (int)(*b)[i * 4 + c]));
	}
	return worst;
}

fn void block_formats_round_trip() @test
{
	char[64] px;
	gradient_block(&px);
	char[16] packed;
	char[64] back;

	textures::encode_bc7(&px, &packed);
	textures::decode_block(dds::DXGI_BC7_UNORM, &packed, &back);
	assert(max_error(&px, &back, 4) <= 6, "BC7 %d", max_error(&px, &back, 4));

	textures::encode_bc4(&px, 3, &packed);
	textures::encode_bc1(&px, &packed[8], false);
	textures::decode_block(dds::DXGI_BC3_UNORM, &packed, &back);
	assert(max_error(&px, &back, 3) <= 16, "BC3 colour (4 levels over the ramp) %d", max_error(&px, &back, 3));

	textures::encode_bc4(&px, 0, &packed);
	textures::encode_bc4(&px, 1, &packed[8]);
	textures::decode_block(dds::DXGI_BC5_UNORM, &packed, &back);
	assert(max_error(&px, &back, 2) <= 4, "BC5 %d", max_error(&px, &back, 2));

	textures::encode_bc4(&px, 0, &packed, true);
	textures::encode_bc4(&px, 1, &packed[8], true);
	textures::decode_block(dds::DXGI_BC5_SNORM, &packed, &back);
	assert(max_error(&px, &back, 2) <= 4, "BC5 signed %d", max_error(&px, &back, 2));
}

fn void bc1_single_colour_is_exact_enough() @test
{
	char[64] px;
	for (int i = 0; i < 16; i++) px[i * 4 : 4] = (char[4]){ 123, 45, 210, 255 }[..];
	char[16] packed;
	char[64] back;
	textures::encode_bc1(&px, &packed, true);
	textures::decode_block(dds::DXGI_BC1_UNORM, &packed, &back);
	assert(max_error(&px, &back, 4) <= 2);
}

fn void resample_keeps_flat_colour_and_averages() @test
{
	@pool()
	{
		Image img = textures::image_new(8, 8, tmem);
		for (sz i = 0; i < img.px.len; i += 4) img.px[i:4] = (char[4]){ 200, 100, 50, 255 }[..];
		ResampleOptions o = { .filter = MITCHELL, .srgb = true };
		Image half = textures::resample(&img, 4, 4, &o, tmem);
		for (sz i = 0; i < half.px.len; i += 4)
		{
			assert(math::abs((int)half.px[i] - 200) <= 1 && math::abs((int)half.px[i + 1] - 100) <= 1 && half.px[i + 3] == 255);
		}
		// black / white columns: linear light averages to sRGB 188, gamma space to 128
		for (uint y = 0; y < 8; y++)
		{
			for (uint x = 0; x < 8; x++)
			{
				char v = x % 2 ? 255 : 0;
				img.px[(sz)(y * 8 + x) * 4 : 4] = (char[4]){ v, v, v, 255 }[..];
			}
		}
		o.filter = BOX;
		Image lin = textures::resample(&img, 4, 4, &o, tmem);
		assert(math::abs((int)lin.px[0] - 188) <= 1, "linear %d", lin.px[0]);
		o.srgb = false;
		Image gam = textures::resample(&img, 4, 4, &o, tmem);
		assert(math::abs((int)gam.px[0] - 128) <= 1, "gamma %d", gam.px[0]);
	};
}

fn void process_downscales_and_rebuilds_mips() @test
{
	@pool()
	{
		// a 64 × 64 BGRA8 texture without mipmaps
		DdsInfo info = { .width = 64, .height = 64, .mips = 1, .dxgi = dds::DXGI_B8G8R8A8_UNORM };
		char[] file = mem::talloc_array(char, dds::LEGACY_HEADER + 64 * 64 * 4);
		uint h = dds::build(&info, file);
		for (sz i = h; i < file.len; i += 4) file[i:4] = (char[4]){ (char)(i % 251), (char)(i % 13 * 9), 90, 255 }[..];
		TextureSettings s = textures::defaults_for(SKYRIM_SE);
		s.downscale = 1;
		Processed r = textures::process("textures\\test\\wall.dds", file, &s, mem)!!;
		assert(r.outcome == CONVERTED && r.kind == DIFFUSE);
		DdsInfo out = dds::parse(r.data)!!;
		assert(out.width == 32 && out.height == 32 && out.mips == 6);
		assert(out.dxgi == dds::DXGI_BC1_UNORM, "SSE stores plain BC1");
		assert(r.data.len == out.header_size + dds::surface_size(&out));
		free(r.data.ptr);

		// already as wanted: kept byte for byte
		s.downscale = 0;
		s.rules[MapKind.DIFFUSE.ordinal] = { KEEP, true, false };
		Processed same = textures::process("textures\\test\\wall.dds", file, &s, mem)!!;
		assert(same.outcome == UNCHANGED);

		// UI keeps its size and loses its mipmaps
		s = textures::defaults_for(SKYRIM_SE);
		s.downscale = 2;
		Processed ui = textures::process("interface\\icons\\wall.dds", file, &s, mem)!!;
		DdsInfo u = dds::parse(ui.data)!!;
		assert(ui.kind == UI && u.width == 64 && u.mips == 1 && u.dxgi == dds::DXGI_BC7_UNORM);
		free(ui.data.ptr);

		// downscaled, it gets new mipmaps although its rule has none
		s.downscale_ui = true;
		Processed small = textures::process("interface\\icons\\wall.dds", file, &s, mem)!!;
		DdsInfo d = dds::parse(small.data)!!;
		assert(d.width == 16 && d.height == 16 && d.mips == 5, "%d × %d, %d mips", d.width, d.height, d.mips);
		assert(small.data.len == d.header_size + dds::surface_size(&d));
		free(small.data.ptr);
	};
}

fn void process_scales_width_and_height_apart() @test
{
	assert(textures::scaled(4096, 1) == 2048 && textures::scaled(2048, 1) == 1024, "4096 × 2048 at 50%");
	assert(textures::scaled(4096, 3) == 512 && textures::scaled(1024, 3) == 128, "4096 × 1024 at 12.5%");
	@pool()
	{
		// a 128 × 64 BGRA8 texture: each axis is scaled on its own, the mipmaps go down to 1 × 1
		DdsInfo info = { .width = 128, .height = 64, .mips = 1, .dxgi = dds::DXGI_B8G8R8A8_UNORM };
		char[] file = mem::talloc_array(char, dds::LEGACY_HEADER + 128 * 64 * 4);
		uint h = dds::build(&info, file);
		for (sz i = h; i < file.len; i += 4) file[i:4] = (char[4]){ (char)(i % 251), (char)(i % 13 * 9), 90, 255 }[..];
		uint[3][3] expected = { { 1, 64, 32 }, { 2, 32, 16 }, { 3, 16, 8 } };
		foreach (e : expected)
		{
			TextureSettings s = textures::defaults_for(SKYRIM_SE);
			s.downscale = (char)e[0];
			Processed r = textures::process("textures\\test\\wide.dds", file, &s, mem)!!;
			DdsInfo out = dds::parse(r.data)!!;
			assert(out.width == e[1] && out.height == e[2], "%d: %d × %d", e[0], out.width, out.height);
			assert(out.mips == textures::full_mip_count(e[1], e[2]));
			assert(r.data.len == out.header_size + dds::surface_size(&out));
			free(r.data.ptr);
		}
		// the name says nothing (diffuse: BC1); tagged as a normal map it gets the normal rule (BC5)
		TextureSettings s = textures::defaults_for(SKYRIM_SE);
		Processed plain = textures::process("textures\\test\\wide.dds", file, &s, mem)!!;
		assert(plain.kind == DIFFUSE && dds::parse(plain.data)!!.dxgi == dds::DXGI_BC1_UNORM);
		free(plain.data.ptr);
		Processed tagged = textures::process("textures\\test\\wide.dds", file, &s, mem, NORMAL)!!;
		assert(tagged.kind == NORMAL && dds::parse(tagged.data)!!.dxgi == dds::DXGI_BC5_UNORM, "the tag picks the rule");
		free(tagged.data.ptr);
	};
}

fn void preview_shows_alpha() @test
{
	char[4] half = { 200, 100, 0, 128 };
	char[4] clear = { 200, 100, 0, 0 };
	char[4] solid = { 200, 100, 0, 255 };
	char[4] out;
	textures::view_pixel(&solid, &out, 0, 0, BLEND, 8);
	assert(out == (char[4]){ 200, 100, 0, 255 }, "opaque: the colour");
	textures::view_pixel(&clear, &out, 0, 0, BLEND, 8);
	assert(out == (char[4]){ textures::CHECKER_LIGHT, textures::CHECKER_LIGHT, textures::CHECKER_LIGHT, 255 }, "transparent: the checkerboard");
	textures::view_pixel(&clear, &out, 8, 0, BLEND, 8);
	assert(out[0] == textures::CHECKER_DARK, "the next square is the other shade");
	textures::view_pixel(&half, &out, 0, 0, BLEND, 8);
	assert(out[0] > textures::CHECKER_LIGHT && out[2] < textures::CHECKER_LIGHT && out[3] == 255, "half: mixed");
	textures::view_pixel(&half, &out, 0, 0, COLOUR, 8);
	assert(out == (char[4]){ 200, 100, 0, 255 }, "colour only: alpha ignored");
	textures::view_pixel(&half, &out, 0, 0, ALPHA, 8);
	assert(out == (char[4]){ 128, 128, 128, 255 }, "alpha only: grey");
}

struct FilterCase
{
	Filter filter;
	char[4] red;
	char[4] green;
}

<*
 Every filter downscaling 2×: an 8-wide image whose red is a step and whose
 green is one bright column, in linear data so the numbers are plain. The
 expected values come from a separate reference (double precision, the same
 kernels, edge pixels repeated, weights normalized), so ±1 for rounding.
*>
fn void resample_filters_downscale_2x() @test
{
	FilterCase[*] cases = {
		{ MITCHELL, { 9, 32, 164, 77 }, { 0, 100, 33, 0 } },
		{ TRIANGLE, { 10, 34, 159, 78 }, { 0, 96, 32, 0 } },
		{ BOX, { 10, 10, 200, 60 }, { 0, 128, 0, 0 } },
		{ POINT, { 10, 10, 200, 60 }, { 0, 255, 0, 0 } },
		{ CATMULL_ROM, { 8, 24, 178, 72 }, { 0, 111, 29, 0 } },
		{ B_SPLINE, { 10, 47, 136, 87 }, { 9, 78, 40, 0 } },
		{ GAUSSIAN, { 10, 38, 151, 81 }, { 4, 90, 33, 0 } },
		{ LANCZOS2, { 8, 24, 178, 71 }, { 0, 111, 30, 0 } },
		{ LANCZOS3, { 7, 22, 182, 70 }, { 0, 114, 35, 0 } },
		{ KAISER, { 7, 22, 181, 70 }, { 0, 113, 34, 0 } },
	};
	assert(cases.len == Filter::len, "a case for every filter");
	char[8] red = { 10, 10, 10, 10, 200, 200, 60, 60 };
	char[8] green = { 0, 0, 0, 255, 0, 0, 0, 0 };
	@pool()
	{
		Image img = textures::image_new(8, 8, tmem);
		for (uint y = 0; y < 8; y++)
		{
			for (uint x = 0; x < 8; x++) img.px[(sz)(y * 8 + x) * 4 : 4] = (char[4]){ red[x], green[x], 128, 255 }[..];
		}
		foreach (c : cases)
		{
			ResampleOptions o = { .filter = c.filter };
			Image half = textures::resample(&img, 4, 4, &o, tmem);
			for (uint y = 0; y < 4; y++)
			{
				for (uint x = 0; x < 4; x++)
				{
					char* p = &half.px[(sz)(y * 4 + x) * 4];
					assert(math::abs((int)p[0] - c.red[x]) <= 1, "%s red %d: %d, not %d", c.filter.key, x, p[0], c.red[x]);
					assert(math::abs((int)p[1] - c.green[x]) <= 1, "%s green %d: %d, not %d", c.filter.key, x, p[1], c.green[x]);
					assert(p[2] == 128 && p[3] == 255, "%s: a flat channel stays flat", c.filter.key);
				}
			}
		}
	};
}

<* A flat colour stays flat through every filter: sRGB or linear, alpha separate or weighting the colour, any size. *>
fn void resample_filters_keep_flat_colour() @test
{
	@pool()
	{
		Image img = textures::image_new(16, 12, tmem);
		for (sz i = 0; i < img.px.len; i += 4) img.px[i:4] = (char[4]){ 200, 100, 50, 180 }[..];
		foreach (f : Filter::values)
		{
			for (int mode = 0; mode < 4; mode++)
			{
				ResampleOptions o = { .filter = f, .srgb = mode & 1 != 0, .weighted_alpha = mode & 2 != 0 };
				foreach (size : (uint[2][*]){ { 8, 6 }, { 4, 3 }, { 5, 7 }, { 1, 1 } })
				{
					Image out = textures::resample(&img, size[0], size[1], &o, tmem);
					for (sz i = 0; i < out.px.len; i += 4)
					{
						assert(math::abs((int)out.px[i] - 200) <= 1 && math::abs((int)out.px[i + 1] - 100) <= 1
							&& math::abs((int)out.px[i + 2] - 50) <= 1 && math::abs((int)out.px[i + 3] - 180) <= 1,
							"%s mode %d to %dx%d: %d %d %d %d", f.key, mode, size[0], size[1], out.px[i], out.px[i + 1], out.px[i + 2], out.px[i + 3]);
					}
				}
			}
		}
	};
}

fn void filters_by_name_and_downscale_default() @test
{
	assert(textures::filter_from_name("LANCZOS3")!! == LANCZOS3);
	assert(textures::filter_from_name("catmull_rom")!! == CATMULL_ROM, "any case");
	assert(@catch(textures::filter_from_name("SINC")));
	foreach (f : Filter::values) assert(textures::filter_from_name(f.key)!! == f);
	foreach (g : TexGame::values)
	{
		TextureSettings s = textures::defaults_for(g);
		assert(s.downscale_filter == MITCHELL && s.filter == MITCHELL, "today's result stays the default");
	}
}

<* The downscale uses downscale_filter, the mipmaps filter. *>
fn void process_uses_the_downscale_filter() @test
{
	@pool()
	{
		DdsInfo info = { .width = 16, .height = 16, .mips = 1, .dxgi = dds::DXGI_B8G8R8A8_UNORM };
		char[] file = mem::talloc_array(char, dds::LEGACY_HEADER + 16 * 16 * 4);
		uint h = dds::build(&info, file);
		for (sz i = h; i < file.len; i += 4) file[i:4] = (char[4]){ (char)(i * 7 % 251), (char)(i % 13 * 9), 90, 255 }[..];
		TextureSettings s = textures::defaults_for(SKYRIM_SE);
		s.downscale = 1;
		s.rules[MapKind.DIFFUSE.ordinal] = { KEEP, false, true };
		s.downscale_filter = POINT;
		s.filter = BOX;
		Processed r = textures::process("textures\\test\\wall.dds", file, &s, mem)!!;
		defer free(r.data.ptr);
		DdsInfo out = dds::parse(r.data)!!;
		assert(out.width == 8 && out.mips == 4 && out.dxgi == dds::DXGI_B8G8R8A8_UNORM);
		char[] top = r.data[out.header_size:8 * 8 * 4];
		for (uint y = 0; y < 8; y++)
		{
			for (uint x = 0; x < 8; x++)
			{
				sz from = h + (sz)((2 * y + 1) * 16 + 2 * x + 1) * 4;
				assert(top[(sz)(y * 8 + x) * 4 : 4] == file[from : 4], "point: the pixel under the centre (%d, %d)", x, y);
			}
		}
		// the mipmaps: box averages of the top level
		char[] mip = r.data[out.header_size + 8 * 8 * 4 : 4 * 4 * 4];
		int sum;
		foreach (k : (int[4]){ 0, 1, 8, 9 }) sum += top[k * 4];
		assert(math::abs((int)mip[0] - (sum + 2) / 4) <= 1, "box mip %d, not %d", mip[0], (sum + 2) / 4);
	};
}
