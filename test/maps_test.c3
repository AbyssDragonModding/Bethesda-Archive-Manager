// The lighting maps of each game's shaders: how they are read from the
// models and material files, and what they do to the large preview.
module bam_nif_tests;
import std::io, std::math;
import bam::meshes, bam::formats::bin;

fn Picture pixels(uint w, uint h, char[4][] colours)
{
	char[] px = mem::new_array(char, (sz)w * h * 4);
	foreach (i, c : colours) px[i * 4 : 4] = c[..];
	return { px, w, h };
}

fn void shows_glow_environment_tint_and_palette_maps() @test
{
	Mesh m = textured_quad(false);
	defer m.free();
	m.compute_shading();
	m.parts[0].look = meshes::look_new();
	m.parts[0].look.spec = false;
	m.images[0].rgba[0] = 120;   // a darker red, so that light added to it doesn't saturate
	char[4] plain = lit_middle(&m, LIT);
	assert(plain[0] > 60 && plain[1] < 10, "red: %s", plain);

	// a glow map lights the texture's own colour (the older games, Skyrim) …
	m.attach_map("t.dds", GLOW, one_pixel(255, 255, 255));
	char[4] glowing = lit_middle(&m, LIT);
	assert(glowing[0] > plain[0] + 30 && glowing[1] < 10, "glowing red: %s against %s", glowing, plain);
	// … or adds its colour as it is (Fallout 4)
	m.parts[0].look.glow_add = true;
	char[4] added = lit_middle(&m, LIT);
	assert(added[1] > 100, "Fallout 4's glow adds its own white: %s", added);
	m.parts[0].look.glow_add = false;
	m.parts[0].maps[LightMap.GLOW.ordinal] = 0;

	// an environment: a white cube map reflected, unless masked off
	m.parts[0].look.env = true;
	char[4][6] white = { { 255, 255, 255, 255 }, { 255, 255, 255, 255 }, { 255, 255, 255, 255 }, { 255, 255, 255, 255 }, { 255, 255, 255, 255 }, { 255, 255, 255, 255 } };
	m.attach_map("t.dds", CUBE, pixels(1, 6, white[..]));
	char[4] shiny = lit_middle(&m, LIT);
	assert(shiny[1] > plain[1] + 20, "the environment shows: %s against %s", shiny, plain);
	m.attach_map("t.dds", ENV_MASK, one_pixel(0, 0, 0));
	char[4] masked = lit_middle(&m, LIT);
	assert(masked[..] == plain[..], "masked off: %s against %s", masked, plain);
	m.parts[0].look.env = false;

	// Skyrim's skin and hair tints multiply the colour
	m.parts[0].look.tint = true;
	m.parts[0].look.tint_color = { 0.4f, 1, 1 };
	char[4] tinted = lit_middle(&m, LIT);
	assert(tinted[0] < plain[0] - 40, "tinted darker red: %s against %s", tinted, plain);
	m.parts[0].look.tint = false;

	// greyscale to palette: the colour comes from the palette's row (the scale) at the texture's green (0 here)
	m.parts[0].look.palette = true;
	m.parts[0].look.palette_scale = 0.2f;
	char[4][4] palette = { { 0, 0, 255, 255 }, { 0, 255, 0, 255 }, { 255, 255, 0, 255 }, { 255, 255, 255, 255 } };
	m.attach_map("t.dds", PALETTE, pixels(2, 2, palette[..]));
	char[4] blue = lit_middle(&m, LIT);
	assert(blue[2] > 100 && blue[0] < 20, "the palette's first row, first column (blue): %s", blue);
	m.parts[0].look.palette_scale = 0.9f;
	char[4] yellow = lit_middle(&m, LIT);
	assert(yellow[0] > 100 && yellow[1] > 100 && yellow[2] < 20, "its second row (yellow): %s", yellow);
}

fn void masks_the_highlight_by_the_normal_maps_alpha() @test
{
	Mesh m = textured_quad(false);
	defer m.free();
	m.compute_shading();
	m.parts[0].look = meshes::look_new();
	m.parts[0].look.spec_from_normal = true;
	m.parts[0].look.gloss = 2;
	m.parts[0].look.spec_strength = 3;
	m.parts[0].look.spec_color = { 0, 1, 0 };
	Picture flat = one_pixel(128, 128, 255);
	m.attach_map("t.dds", NORMAL, flat);
	char[4] highlight = lit_middle(&m, LIT);
	m.parts[0].normal_map = 0;
	Picture dull = one_pixel(128, 128, 255);
	dull.rgba[3] = 0;
	m.attach_map("t.dds", NORMAL, dull);
	char[4] none = lit_middle(&m, LIT);
	assert(highlight[1] > none[1] + 20, "a green highlight where the alpha lets it: %s against %s", highlight, none);
	assert(none[1] < 10, "no highlight where it doesn't: %s", none);
}

fn void lights_starfield_emission_and_occlusion() @test
{
	Mesh m = textured_quad(false);
	defer m.free();
	m.pbr = true;
	m.compute_shading();
	m.parts[0].look = meshes::look_new();
	char[4] plain = lit_middle(&m, PBR);
	m.attach_map("t.dds", OCCLUSION, one_pixel(0, 0, 0));
	char[4] occluded = lit_middle(&m, PBR);
	assert(occluded[0] < plain[0], "occlusion darkens: %s against %s", occluded, plain);
	m.parts[0].maps[LightMap.OCCLUSION.ordinal] = 0;
	m.attach_map("t.dds", GLOW, one_pixel(0, 0, 255));
	char[4] off = lit_middle(&m, PBR);
	assert(off[..] == plain[..], "an emissive map its material doesn't turn on does nothing");
	m.parts[0].look.sf_emit = true;
	m.parts[0].look.sf_emissive = { 1, 1, 1, 1 };
	char[4] lit = lit_middle(&m, PBR);
	assert(lit[2] > plain[2] + 40, "turned on, it glows blue: %s against %s", lit, plain);
}

fn void writes_a_fallout4_material(bin::Writer* w, uint version)
{
	w.bytes("BGSM");
	w.u32(version);
	w.u32(3);                                         // tile flags
	foreach (float f : { 0.0f, 0.0f, 1.0f, 1.0f, 1.0f }) f32(w, f);   // UV offset and scale, alpha
	w.u8(0);                                          // blend
	w.u32(6);
	w.u32(7);
	w.u8(128);                                        // test threshold
	foreach (char b : { 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0 }) w.u8(b);   // test, z, reflections, decal, two sided, …, refraction
	f32(w, 0);                                        // refraction power
	w.u8(1);                                          // environment mapping
	f32(w, 0.7f);                                     // its mask scale
	w.u8(1);                                          // greyscale to palette
	foreach (String s : { "a_d.dds", "a_n.dds", "a_s.dds", "a_grad.dds", "cube_e.dds", "a_em.dds", "", "", "" })
	{
		w.u32((uint)s.len + 1);
		w.bytes(s);
		w.u8(0);
	}
	w.u8(0);                                          // editor alpha reference
	w.u8(0);                                          // rim lighting
	f32(w, 2);
	f32(w, 0.5f);                                     // back light power
	w.u8(1);                                          // subsurface
	f32(w, 0.3f);                                     // its rolloff
	w.u8(1);                                          // specular
	foreach (float f : { 1.0f, 0.5f, 0.25f, 2.0f, 0.6f, 5.0f, -1.0f, -1.0f, -1.0f, -1.0f, -1.0f, -1.0f }) f32(w, f);
	w.u32(0);                                         // root material
	w.u8(0);                                          // anisotropic
	w.u8(1);                                          // emission
	foreach (float f : { 0.0f, 1.0f, 0.0f, 2.0f }) f32(w, f);   // its colour and multiple
	w.u8(0);                                          // model space normals
	w.u8(0);                                          // external emittance
	w.u8(1);                                          // back lighting
	foreach (char b : { 1, 0, 1, 0, 0, 0 }) w.u8(b);   // shadows, …, glow map (off)
	w.u8(0);
	w.u8(0);                                          // window and eye environment
	w.u8(0);                                          // hair
	foreach (float f : { 1.0f, 1.0f, 1.0f }) f32(w, f);
	foreach (char b : { 0, 0, 0, 0 }) w.u8(b);
	foreach (float f : { 0.0f, 0.0f, 0.0f, 0.0f, 0.0f }) f32(w, f);   // tessellation (before version 3)
	f32(w, 0.5f);                                     // palette scale
	w.u8(0);
}

fn void reads_a_fallout4_materials_look() @test
{
	bin::Writer w;
	w.init(tmem);
	writes_a_fallout4_material(&w, 2);
	String[LightMap::len] paths;
	Look l = meshes::bgsm_look(w.view(), &paths)!!;
	assert(l.spec && l.smooth_spec, "a smooth-spec highlight");
	assert(l.spec_color == (float[3]){ 1, 0.5f, 0.25f } && l.spec_strength == 2 && math::abs(l.gloss - 0.6f) < 1e-6, "its colour %s, strength %s, smoothness %s", l.spec_color, l.spec_strength, l.gloss);
	assert(l.emit && l.emissive == (float[3]){ 0, 2, 0 } && l.glow_add, "green emission × 2, added: %s", l.emissive);
	assert(l.env && math::abs(l.env_scale - 0.7f) < 1e-6, "an environment, scaled");
	assert(l.palette && l.palette_scale == 0.5f, "greyscale to palette");
	assert(l.backlight_power == 0.5f && math::abs(l.effect1 - 0.3f) < 1e-6, "back light %s, subsurface %s", l.backlight_power, l.effect1);
	assert(paths[LightMap.SPECULAR.ordinal] == "a_s.dds" && paths[LightMap.PALETTE.ordinal] == "a_grad.dds", "its maps");
	assert(paths[LightMap.CUBE.ordinal] == "cube_e.dds" && paths[LightMap.ENV_MASK.ordinal] == "a_em.dds" && !paths[LightMap.GLOW.ordinal].len, "slot 5 the environment mask (no glow map)");
	// cut short: not read
	if (try meshes::bgsm_look(w.view()[:200], &paths)) assert(false, "a truncated file is refused");
}
