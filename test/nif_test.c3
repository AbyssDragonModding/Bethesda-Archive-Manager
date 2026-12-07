module bam_nif_tests;
import std::io, std::io::file, std::os::env, std::collections::list, std::math, std::time, std::thread, std::atomic;
import bam::meshes, bam::formats, bam::formats::bin, bam::core::threading;

// ---------------------------------------------------------------- building small .nif files

fn void f32(bin::Writer* w, float f) => w.u32(bitcast(f, uint));

fn void export_string(bin::Writer* w, String s)
{
	w.u8((char)(s.len + 1));
	w.bytes(s);
	w.u8(0);
}

<* NiObjectNET + NiAVObject. `rot` row-major. *>
fn void av(bin::Writer* w, uint bsver, float[3] t, float[9] rot = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }, uint flags = 0, int[] props = {})
{
	w.u32(0);              // name
	w.u32(0);              // extra data
	w.u32(uint::max);      // controller
	if (bsver > 26) { w.u32(flags); } else { w.u16((ushort)flags); }
	foreach (v : t) f32(w, v);
	foreach (v : rot) f32(w, v);
	f32(w, 1);
	if (bsver <= 34)
	{
		w.u32((uint)props.len);
		foreach (p : props) w.u32((uint)p);
	}
	w.u32(uint::max);      // collision
}

fn void node(bin::Writer* w, uint bsver, int[] children, float[3] t, float[9] rot = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }, uint flags = 0)
{
	av(w, bsver, t, rot, flags);
	w.u32((uint)children.len);
	foreach (c : children) w.u32((uint)c);
	if (bsver < 130) w.u32(0);   // effects
}

fn char[] nif(uint user_version, uint bsver, String[] types, ushort[] type_of, char[][] blocks)
{
	bin::Writer w;
	w.init(tmem);
	w.bytes("Gamebryo File Format, Version 20.2.0.7\n");
	w.u32(0x14020007);
	w.u8(1);
	w.u32(user_version);
	w.u32((uint)blocks.len);
	w.u32(bsver);
	export_string(&w, "test");
	if (bsver > 130) w.u32(0);
	if (bsver < 131) export_string(&w, "");
	export_string(&w, "");
	if (bsver >= 103) export_string(&w, "");
	w.u16((ushort)types.len);
	foreach (t : types)
	{
		w.u32((uint)t.len);
		w.bytes(t);
	}
	foreach (t : type_of) w.u16(t);
	foreach (b : blocks) w.u32((uint)b.len);
	w.u32(0);
	w.u32(0);
	w.u32(0);
	foreach (b : blocks) w.bytes(b);
	w.u32(1);
	w.u32(0);
	return w.view();
}

fn char[] done(bin::Writer* w) => w.view();

<* NiGeometry after its data and skin references: material data, shader and alpha properties. *>
fn void geometry_tail(bin::Writer* w, uint bsver, int shader = -1, int alpha = -1)
{
	if (bsver <= 34) return;
	w.u32(0);              // materials
	w.u32(uint::max);      // active material
	w.u8(0);               // dirty
	w.u32((uint)shader);
	w.u32((uint)alpha);
}

fn bin::Writer writer()
{
	bin::Writer w;
	w.init(tmem);
	return w;
}

fn bool near(float a, float b) => math::abs(a - b) < 1e-4f;

fn void assert_vertex(Mesh* m, sz i, float x, float y, float z)
{
	assert(near(m.pos[i * 3], x) && near(m.pos[i * 3 + 1], y) && near(m.pos[i * 3 + 2], z),
		"vertex %d: %s %s %s", i, m.pos[i * 3], m.pos[i * 3 + 1], m.pos[i * 3 + 2]);
}

// ---------------------------------------------------------------- tests

<* Skyrim SE: a BSTriShape under a moved node. *>
fn char[] skyrim_se_file(bool hidden_shape = false)
{
	bin::Writer root = writer();
	node(&root, 100, { 1 }, { 0, 0, 10 });
	bin::Writer shape = writer();
	av(&shape, 100, { 1, 0, 0 }, flags: hidden_shape ? 1 : 0);
	shape.zeros(16);                     // bounding sphere
	shape.u32(uint::max);                // skin
	shape.u32(uint::max);                // shader
	shape.u32(uint::max);                // alpha
	shape.u64(4 | 1ul << 44);            // 16 bytes a vertex, positions
	shape.u16(1);                        // triangles
	shape.u16(3);                        // vertices
	shape.u32(3 * 16 + 6);
	float[9] v = { 0, 0, 0, 1, 0, 0, 0, 1, 0 };
	for (int i = 0; i < 3; i++)
	{
		f32(&shape, v[i * 3]);
		f32(&shape, v[i * 3 + 1]);
		f32(&shape, v[i * 3 + 2]);
		shape.u32(0);                    // bitangent x
	}
	shape.u16(0);
	shape.u16(1);
	shape.u16(2);
	shape.u32(0);                        // particle data
	return nif(12, 100, { "BSFadeNode", "BSTriShape" }, { 0, 1 }, { root.view(), shape.view() });
}

fn void reads_skyrim_se_shapes() @test
{
	Mesh m = meshes::load(skyrim_se_file(), mem)!!;
	defer m.free();
	assert(m.shapes == 1 && m.vertex_count() == 3 && m.triangle_count() == 1);
	assert_vertex(&m, 0, 1, 0, 10);
	assert_vertex(&m, 1, 2, 0, 10);
	assert_vertex(&m, 2, 1, 1, 10);

	Mesh h = meshes::load(skyrim_se_file(hidden_shape: true), mem)!!;
	defer h.free();
	assert(h.shapes == 0 && h.triangle_count() == 0, "hidden shapes are left out");
}

<* Skyrim LE / Fallout 3: NiTriShape + NiTriShapeData under a turned node, and NiTriStrips. *>
fn void reads_ni_tri_shapes_and_strips() @test
{
	foreach (uint bsver : { 34, 83 })
	{
		uint user = bsver == 34 ? 11 : 12;
		bin::Writer root = writer();
		// 90° around Z: (1, 0, 0) → (0, 1, 0)
		node(&root, bsver, { 1, 3, 5 }, { 0, 0, 0 }, { 0, -1, 0, 1, 0, 0, 0, 0, 1 });
		bin::Writer shape = writer();
		av(&shape, bsver, { 0, 0, 0 });
		shape.u32(2);                        // data
		shape.u32(uint::max);                // skin
		geometry_tail(&shape, bsver);
		bin::Writer data = writer();
		data.u32(0);                         // group
		data.u16(4);
		data.u16(0);                         // keep, compress
		data.u8(1);
		float[12] v = { 0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0 };
		foreach (f : v) f32(&data, f);
		data.u16(0x1001);                    // UVs and tangents
		if (bsver > 34) data.u32(0);         // material CRC
		data.u8(1);                          // normals
		data.zeros(4 * 12 + 4 * 24);
		data.zeros(16);
		data.u8(1);                          // colours
		data.zeros(4 * 16);
		data.zeros(4 * 8);                   // UVs
		data.u16(0);
		data.u32(uint::max);
		data.u16(2);                         // triangles
		data.u32(6);
		data.u8(1);
		foreach (ushort i : { 0, 1, 2, 0, 2, 3 }) data.u16(i);
		data.u16(0);

		// strips: the same quad as one strip 1 0 2 3 → (1 0 2), then (2 0 3): odd ones turn around
		bin::Writer strips = writer();
		av(&strips, bsver, { 0, 0, 5 });
		strips.u32(4);
		strips.u32(uint::max);
		geometry_tail(&strips, bsver);
		bin::Writer sdata = writer();
		sdata.u32(0);
		sdata.u16(4);
		sdata.u16(0);
		sdata.u8(1);
		foreach (f : v) f32(&sdata, f);
		sdata.u16(0);
		if (bsver > 34) sdata.u32(0);
		sdata.u8(0);
		sdata.zeros(16);
		sdata.u8(0);
		sdata.u16(0);
		sdata.u32(uint::max);
		sdata.u16(2);
		sdata.u16(1);                        // one strip
		sdata.u16(4);
		sdata.u8(1);
		foreach (ushort i : { 1, 0, 2, 3 }) sdata.u16(i);

		bin::Writer hidden = writer();
		av(&hidden, bsver, { 0, 0, 0 }, flags: 1);
		hidden.u32(2);

		char[] file = nif(user, bsver, { "NiNode", "NiTriShape", "NiTriShapeData", "NiTriStrips", "NiTriStripsData" },
			{ 0, 1, 2, 3, 4, 1 }, { root.view(), shape.view(), data.view(), strips.view(), sdata.view(), hidden.view() });
		Mesh m = meshes::load(file, mem)!!;
		defer m.free();
		assert(m.shapes == 2, "bsver %d: %d shapes", bsver, m.shapes);
		assert(m.vertex_count() == 8 && m.triangle_count() == 4);
		assert_vertex(&m, 1, 0, 1, 0);       // turned by the node
		assert_vertex(&m, 2, -1, 1, 0);
		assert_vertex(&m, 5, 0, 1, 5);       // the strips' node: turned, then moved
		assert(m.tris[6] == 5 && m.tris[7] == 4 && m.tris[8] == 6);
		assert(m.tris[9] == 6 && m.tris[10] == 4 && m.tris[11] == 7, "odd strip triangles turn around");
	}
}

<* Fallout 4: half-precision positions, 32-bit triangle count. *>
fn void reads_fallout4_half_precision() @test
{
	bin::Writer root = writer();
	node(&root, 130, { 1 }, { 0, 0, 0 });
	bin::Writer shape = writer();
	av(&shape, 130, { 0, 0, 0 });
	shape.zeros(16);
	shape.u32(uint::max);
	shape.u32(uint::max);
	shape.u32(uint::max);
	shape.u64(2 | 1ul << 44);            // 8 bytes a vertex: half3 + half
	shape.u32(1);
	shape.u16(3);
	shape.u32(3 * 8 + 6);
	foreach (ushort h : { 0, 0, 0, 0,  0x3C00, 0, 0, 0,  0, 0x4000, 0xBC00, 0 }) shape.u16(h);   // 1.0, 2.0, -1.0
	shape.u16(0);
	shape.u16(1);
	shape.u16(2);
	Mesh m = meshes::load(nif(12, 130, { "NiNode", "BSTriShape" }, { 0, 1 }, { root.view(), shape.view() }), mem)!!;
	defer m.free();
	assert(m.triangle_count() == 1);
	assert_vertex(&m, 1, 1, 0, 0);
	assert_vertex(&m, 2, 0, 2, -1);
}

// ---------------------------------------------------------------- Morrowind and Oblivion

fn void sized(bin::Writer* w, String s)
{
	w.u32((uint)s.len);
	w.bytes(s);
}

<* NiObjectNET + NiAVObject of an old file (4.0.0.2 or 20.0.0.4). *>
fn void old_av(bin::Writer* w, bool morrowind, float[3] t, int[] props = {}, ushort flags = 0)
{
	sized(w, "name");
	if (morrowind) { w.u32(uint::max); } else { w.u32(0); }   // extra data: one reference / a list
	w.u32(uint::max);                    // controller
	w.u16(flags);
	foreach (v : t) f32(w, v);
	foreach (float v : { 1, 0, 0, 0, 1, 0, 0, 0, 1 }) f32(w, v);
	f32(w, 1);
	if (morrowind) w.zeros(12);          // velocity
	w.u32((uint)props.len);
	foreach (p : props) w.u32((uint)p);
	if (morrowind)
	{
		w.u32(1);                        // a bounding box
		w.u32(1);
		w.zeros(60);
	}
	else
	{
		w.u32(uint::max);                // collision
	}
}

fn void old_node(bin::Writer* w, bool morrowind, int[] children, float[3] t = { 0, 0, 0 })
{
	old_av(w, morrowind, t);
	w.u32((uint)children.len);
	foreach (c : children) w.u32((uint)c);
	w.u32(0);                            // effects
}

<* Morrowind writes each block's type name in front of it, and has no block table. *>
fn char[] morrowind_file(String[] types, char[][] blocks)
{
	bin::Writer w = writer();
	w.bytes("NetImmerse File Format, Version 4.0.0.2\n");
	w.u32(0x04000002);
	w.u32((uint)blocks.len);
	foreach (i, b : blocks)
	{
		sized(&w, types[i]);
		w.bytes(b);
	}
	w.u32(1);
	w.u32(0);
	return w.view();
}

fn void reads_morrowind_models() @test
{
	bin::Writer root = writer();
	old_node(&root, true, { 2, 7 }, { 0, 0, 10 });
	bin::Writer mystery = writer();           // a block type the reader doesn't know: found past it by name
	mystery.bytes("\x01\x02\x03\x04\x05\x06\x07");
	bin::Writer shape = writer();
	old_av(&shape, true, { 1, 0, 0 }, { 3, 5 });
	shape.u32(4);                            // data
	shape.u32(uint::max);                    // skin
	bin::Writer texturing = writer();
	sized(&texturing, "");
	texturing.u32(uint::max);
	texturing.u32(uint::max);
	texturing.u16(0);                        // flags
	texturing.u32(2);                        // apply mode
	texturing.u32(7);                        // textures
	texturing.u32(1);                        // base texture
	texturing.u32(6);                        // its source
	texturing.zeros(12 + 4 + 2);             // clamp, filter, UV set; PS2; unknown
	for (int i = 0; i < 6; i++) texturing.u32(0);
	bin::Writer data = writer();
	data.u16(3);
	data.u32(0x01F2A3B4);                    // "has vertices": an old pointer, so not 0 or 1
	foreach (float f : { 0, 0, 0,  1, 0, 0,  0, 1, 0 }) f32(&data, f);
	data.u32(0);                             // normals
	data.zeros(16);
	data.u32(0);                             // colours
	data.u16(1);                             // UV sets
	data.u32(1);
	foreach (float f : { 0, 0,  1, 0,  0, 1 }) f32(&data, f);
	data.u16(1);                             // triangles
	data.u32(3);
	foreach (ushort i : { 0, 1, 2 }) data.u16(i);
	data.u16(0);                             // match groups
	bin::Writer alpha = writer();
	sized(&alpha, "");
	alpha.u32(uint::max);
	alpha.u32(uint::max);
	alpha.u16(0x200 | 0xED);
	alpha.u8(100);
	bin::Writer source = writer();
	sized(&source, "");
	source.u32(uint::max);
	source.u32(uint::max);
	source.u8(1);
	sized(&source, "Tx_Test.tga");
	source.zeros(13);
	bin::Writer collision = writer();        // its shape must not be drawn
	old_node(&collision, true, { 8 });
	bin::Writer collision_shape = writer();
	old_av(&collision_shape, true, { 0, 0, 0 });
	collision_shape.u32(4);
	collision_shape.u32(uint::max);

	char[] file = morrowind_file(
		{ "NiNode", "NiMysteryBlock", "NiTriShape", "NiTexturingProperty", "NiTriShapeData", "NiAlphaProperty", "NiSourceTexture", "RootCollisionNode", "NiTriShape" },
		{ root.view(), mystery.view(), shape.view(), texturing.view(), data.view(), alpha.view(), source.view(), collision.view(), collision_shape.view() });
	Mesh m = meshes::load(file, mem)!!;
	defer m.free();
	assert(m.shapes == 1 && m.vertex_count() == 3 && m.triangle_count() == 1, "%d shapes, %d triangles", m.shapes, m.triangle_count());
	assert(!m.partial);
	assert_vertex(&m, 0, 1, 0, 10);
	assert_vertex(&m, 2, 1, 1, 10);
	assert(near(m.uv[2], 1) && near(m.uv[5], 1));
	assert(m.parts[0].texture == "Tx_Test.tga", "texture: %s", m.parts[0].texture);
	assert(m.parts[0].alpha_test && m.parts[0].alpha_ref == 100);
}

<* Oblivion (20.0.0.4): the header lists the block types, but not their sizes. *>
fn char[] oblivion_file(String[] types, ushort[] type_of, char[][] blocks)
{
	bin::Writer w = writer();
	w.bytes("Gamebryo File Format, Version 20.0.0.4\n");
	w.u32(0x14000004);
	w.u8(1);
	w.u32(11);
	w.u32((uint)blocks.len);
	w.u32(11);
	export_string(&w, "test");
	export_string(&w, "");
	export_string(&w, "");
	w.u16((ushort)types.len);
	foreach (t : types) sized(&w, t);
	foreach (t : type_of) w.u16(t);
	w.u32(0);                                // groups
	foreach (b : blocks) w.bytes(b);
	w.u32(1);
	w.u32(0);
	return w.view();
}

fn void reads_oblivion_models() @test
{
	foreach (bool unknown_after : { false, true })
	{
		bin::Writer root = writer();
		old_node(&root, false, unknown_after ? (int[]){ 1, 5 } : (int[]){ 1 });
		bin::Writer strips = writer();
		old_av(&strips, false, { 0, 0, 2 }, { 2 });
		strips.u32(3);                       // data
		strips.u32(uint::max);               // skin
		strips.u8(0);                        // no shader
		bin::Writer texturing = writer();
		sized(&texturing, "");
		texturing.u32(0);
		texturing.u32(uint::max);
		texturing.u32(2);                    // apply mode
		texturing.u32(7);
		texturing.u8(1);                     // base texture
		texturing.u32(4);
		texturing.zeros(12);                 // clamp, filter, UV set
		texturing.u8(0);                     // no transform
		for (int i = 0; i < 6; i++) texturing.u8(0);
		texturing.u32(0);                    // shader textures
		bin::Writer data = writer();
		data.u32(0);                         // group
		data.u16(4);
		data.u16(0);
		data.u8(1);
		foreach (float f : { 0, 0, 0,  1, 0, 0,  1, 1, 0,  0, 1, 0 }) f32(&data, f);
		data.u16(1);                         // one UV set
		data.u8(0);                          // normals
		data.zeros(16);
		data.u8(0);                          // colours
		data.zeros(4 * 8);
		data.u16(0);
		data.u32(uint::max);
		data.u16(2);
		data.u16(1);                         // one strip of 4
		data.u16(4);
		data.u8(1);
		foreach (ushort i : { 1, 0, 2, 3 }) data.u16(i);
		bin::Writer source = writer();
		sized(&source, "");
		source.u32(0);
		source.u32(uint::max);
		source.u8(1);
		sized(&source, "Textures\\Clutter\\Test.dds");
		source.u32(uint::max);
		source.zeros(12 + 1 + 1);
		bin::Writer particles = writer();    // a block type the reader doesn't know
		particles.zeros(40);

		String[] types = { "NiNode", "NiTriStrips", "NiTexturingProperty", "NiTriStripsData", "NiSourceTexture", "NiMysteryParticles" };
		char[] file = unknown_after
			? oblivion_file(types, { 0, 1, 2, 3, 4, 5 }, { root.view(), strips.view(), texturing.view(), data.view(), source.view(), particles.view() })
			: oblivion_file(types[:5], { 0, 1, 2, 3, 4 }, { root.view(), strips.view(), texturing.view(), data.view(), source.view() });
		Mesh m = meshes::load(file, mem)!!;
		defer m.free();
		assert(m.shapes == 1 && m.triangle_count() == 2, "%d shapes, %d triangles", m.shapes, m.triangle_count());
		assert(m.partial == unknown_after, "a block it can't read past marks the model partial");
		assert_vertex(&m, 3, 0, 1, 2);
		assert(m.tris[3] == 2 && m.tris[4] == 0 && m.tris[5] == 3, "odd strip triangles turn around");
		assert(m.parts[0].texture == "Textures\\Clutter\\Test.dds");
	}
}

fn void refuses_other_files() @test
{
	assert(@catch(meshes::load("not a nif at all", mem)) == meshes::NOT_A_NIF);
	char[] between = nif(12, 160, { "NiNode" }, { 0 }, { {} });
	assert(@catch(meshes::load(between, mem)) == meshes::UNSUPPORTED_NIF);
	char[] cut = skyrim_se_file();
	assert(@catch(meshes::load(cut[:cut.len - 40], mem)) != (fault){}, "a cut file is refused");
}

fn void renders_a_triangle() @test
{
	Mesh m = meshes::load(skyrim_se_file(), mem)!!;
	defer m.free();
	meshes::Bounds b = meshes::bounds(&m);
	assert(near(b.center[0], 1.5f) && near(b.center[2], 10));
	char[] px = alloc::new_array(tmem, char, 64 * 64 * 4);
	meshes::render(&m, &b, meshes::turntable(0, 1.5f), 64, px, { 1, 1, 1 });   // from above: the triangle lies flat
	assert(px[3] == 0, "the corner is empty");
	uint covered;
	for (sz i = 3; i < px.len; i += 4) if (px[i]) covered++;
	assert(covered > 50, "the triangle is drawn (%d pixels)", covered);
}

<*
 Not a check by itself: set BAM_NIF_ARCHIVES to archive paths separated by ';'
 and every .nif in them is read, with a summary in build/nif_scan.txt
 (the test runner hides what tests print). It counts the shapes that name a
 texture, and looks for the textures of the first BAM_NIF_TEXTURES models
 (a number) in the archive's folder.
*>
fn void reads_real_archives() @test
{
	String list = env::tget_var("BAM_NIF_ARCHIVES") ?? "";
	if (!list.len) return;
	File out = file::open("build/nif_scan.txt", "w")!!;
	TaskPool own;    // BAM_NIF_BENCH draws on the pool: one of this test's own
	own.init();
	threading::global_pool = &own;
	defer
	{
		wait_idle(&own);
		threading::global_pool = null;
		own.destroy();
	}
	defer (void)out.close();
	defer meshes::forget_texture_index();
	skips.init(mem);
	defer skips.free();
	meshes::skip_hook = &count_skip;
	defer meshes::skip_hook = null;
	foreach (path : list.tsplit(";"))
	{
		Archive* a = formats::open(path)!!;
		defer a.close();
		uint ok, empty, failed, partial;
		uint shown;
		ulong tris;
		uint parts, named, models_looked, wanted, found, missing_geometry, maps;
		uint look = (env::tget_var("BAM_NIF_TEXTURES") ?? "0").to_uint() ?? 0;
		uint limit = (env::tget_var("BAM_NIF_LIMIT") ?? "0").to_uint() ?? 0;   // 0: every model
		uint step = (env::tget_var("BAM_NIF_STEP") ?? "1").to_uint() ?? 1;     // every n-th model (a sample)
		uint seen;
		uint related = (env::tget_var("BAM_NIF_RELATED") ?? "0").to_uint() ?? 0;   // models whose files are collected
		uint related_models, related_found, related_missing;
		String only = env::tget_var("BAM_NIF_ONLY") ?? "";   // models whose path holds this: their parts' alpha listed
		uint bgem_read, bgem_bad, bgem_falloff;
		uint effects, effects_coloured, effects_added, effects_falloff, thinned, vertex_coloured, tint_multiply, tint_lerp;
		uint nif_test, nif_blend, materials_read, bad_materials, mat_test, mat_blend, mat_differ, ref_differ;
		uint sf_parts, sf_test, sf_blend, sf_add, sf_vertex_alpha, sf_vertex_blend;
		uint[LightMap::len] kind_named;   // parts naming each map (the model or its material)
		uint[LightMap::len] kind_found;   // parts given each map
		uint look_spec, look_env, look_parallax, look_msn, look_facegen, look_tint, look_rim, look_soft, look_back, look_palette, look_f76, look_sf_emit, look_emit;
		uint bench = (env::tget_var("BAM_NIF_BENCH") ?? "0").to_uint() ?? 0;   // models whose lit drawing is timed
		String dir = path[:path.rindex_of_char('\\') ?? 0];
		meshes::GeometrySource src = { dir, a };
		String dump = env::tget_var("BAM_DUMP") ?? "";   // a file of this archive or its folder: saved to build/dump.bin
		String for_nifskope = env::tget_var("BAM_NIF_NIFSKOPE") ?? "";   // a .nif of this archive: extracted as a double click does, into build/nifskope
		if (for_nifskope.len)
		{
			for (sz i = 0; i < a.len(); i++)
			{
				if (a.entries[i].path != for_nifskope) continue;
				String? target = meshes::extract_for_nifskope(a, i, "build\\nifskope");
				if (catch err = target)
				{
					io::fprintfn(&out, "  %s: not extracted for NifSkope: %s", for_nifskope, err)!!;
				}
				else
				{
					io::fprintfn(&out, "  %s: extracted for NifSkope to %s", for_nifskope, target)!!;
				}
			}
			continue;
		}
		if (dump.len)
		{
			char[]? bytes = meshes::find_file(dump, dir, a);
			if (try bytes) file::save("build/dump.bin", bytes)!!;
			continue;
		}
		for (sz i = 0; i < a.len(); i++)
		{
			String name = a.entries[i].path;
			if (!name.ends_with(".nif")) continue;
			if (only.len && !name.contains(only)) continue;
			if (seen++ % math::max(step, 1u) != 0) continue;
			if (limit && ok + empty + failed >= limit) break;
			@pool()
			{
				char[] data = a.read(tmem, i)!!;
				Mesh? m = meshes::load(data, mem, &meshes::read_geometry, &src);
				if (catch err = m)
				{
					failed++;
					if (shown++ < 25) io::fprintfn(&out, "  %s: %s", name, err)!!;
					continue;
				}
				if (m.triangle_count() == 0)
				{
					empty++;
					if (shown++ < 25) io::fprintfn(&out, "  %s: no triangles", name)!!;
				}
				else
				{
					ok++;
				}
				if (m.partial)
				{
					partial++;
					if (shown++ < 25) io::fprintfn(&out, "  %s: partly read (%d .mesh files not found)", name, m.missing_geometry)!!;
				}
				missing_geometry += m.missing_geometry;
				if (related_models < related)
				{
					related_models++;
					ScanFiles sf = { dir, a };
					meshes::RelatedSource rs = { &sf, &scan_exists, &scan_read, dir };
					List{String} rfound;
					List{String} missing;
					rfound.init(tmem);
					missing.init(tmem);
					if (catch err = meshes::related_files(data, &rs, &rfound, &missing, tmem))
					{
						io::fprintfn(&out, "  %s: files not collected: %s", name, err)!!;
					}
					related_found += (uint)rfound.len();
					related_missing += (uint)missing.len();
					if (related_models <= 3)
					{
						io::fprintfn(&out, "  %s needs:", name)!!;
						foreach (f : rfound) io::fprintfn(&out, "      %s", f)!!;
						foreach (f : missing) io::fprintfn(&out, "      (not found) %s", f)!!;
					}
					else if (missing.len() && shown++ < 40)
					{
						foreach (f : missing) io::fprintfn(&out, "  %s: needs %s, not found", name, f)!!;
					}
				}
				tris += (ulong)m.triangle_count();
				if (m.col.len() && (env::tget_var("BAM_NIF_TINT") ?? "").len)
				{
					// BAM_NIF_TINT: which materials of Starfield models with vertex colours tint by them
					foreach (&part : m.parts)
					{
						if (!part.material.len || meshes::is_bgsm(part.material)) continue;
						meshes::VertexTintMode? mode = meshes::material_vertex_tint(part.material, dir);
						if (catch mode) continue;
						if (mode == MULTIPLY) tint_multiply++;
						if (mode == LERP) tint_lerp++;
						if (mode != NONE && tint_multiply + tint_lerp <= 12) io::fprintfn(&out, "  tinted by vertex colours (%s): %s %s", mode, name, part.material)!!;
					}
				}
				if (m.col.len())
				{
					vertex_coloured++;
					assert(m.col.len() == m.vertex_count() * 4, "%s: a colour for each vertex", name);
				}
				foreach (&part : m.parts)
				{
					parts++;
					if (part.key().len) named++;
				}
				if (models_looked < look && meshes::texture_count(&m))
				{
					models_looked++;
					uint w = meshes::texture_count(&m);
					// alpha as the model gives it, and as its material files do (Fallout 4, 76)
					foreach (&part : m.parts)
					{
						if (part.effect)
						{
							effects++;
							if (part.effect_color != (float[4]){ 1, 1, 1, 1 }) effects_coloured++;
							if (part.alpha_add) effects_added++;
							if (part.falloff) effects_falloff++;
							if (effects <= 4) io::fprintfn(&out, "  effect %s: %s colour %s falloff %s %s, blend %s add %s", name, part.key(), part.effect_color, part.falloff, part.falloff_params, part.alpha_blend, part.alpha_add)!!;
						}
						if (part.alpha_test) nif_test++;
						if (part.alpha_blend) nif_blend++;
						if (part.transparency > 0 && (part.alpha_test || part.alpha_blend)) thinned++;
						if (part.material_tint && part.vertex_use == MULTIPLY) tint_multiply++;
						if (part.material_tint && part.vertex_use == LERP)
						{
							if (tint_lerp++ < 3) io::fprintfn(&out, "  vertex tint (lerp) %s: %s", name, part.material)!!;
						}
						if (!meshes::is_bgsm(part.material)) continue;
						char[]? mb = meshes::find_file(meshes::normalize_material_path(part.material), dir, a);
						if (catch mb) continue;
						if ((String)mb[:4] == "BGEM")
						{
							meshes::EffectMaterial? em = meshes::bgem_effect(mb);
							if (catch em)
							{
								bgem_bad++;
								if (bgem_bad <= 3) io::fprintfn(&out, "  %s: .bgem version %d not read", part.material, bin::read_u32_at(mb, 4))!!;
							}
							else
							{
								bgem_read++;
								if (em.falloff) bgem_falloff++;
								if (bgem_read <= 4) io::fprintfn(&out, "  %s (version %d): colour %s falloff %s %s", part.material, bin::read_u32_at(mb, 4), em.color, em.falloff, em.falloff_params)!!;
							}
						}
						meshes::MaterialAlpha? ma = meshes::bgsm_alpha(mb);
						if (catch ma) { bad_materials++; continue; }
						materials_read++;
						if (ma.test) mat_test++;
						if (ma.blend) mat_blend++;
						if (ma.test != part.alpha_test || ma.blend != part.alpha_blend)
						{
							if (mat_differ++ < 6) io::fprintfn(&out, "  %s: %s: material test %s blend %s, model test %s blend %s", name, part.material, ma.test, ma.blend, part.alpha_test, part.alpha_blend)!!;
						}
						if (ma.test && part.alpha_test && ma.ref != part.alpha_ref) ref_differ++;
					}
					uint f = meshes::load_textures(&m, dir, a);
					maps += meshes::load_maps(&m, dir, a);
					// which maps the parts name and were given, and what their looks turn on
					foreach (&part : m.parts)
					{
						foreach (kind : LightMap::values)
						{
							if (part.map_path[kind.ordinal].len) kind_named[kind.ordinal]++;
							if (part.map(kind)) kind_found[kind.ordinal]++;
						}
						Look* l = &part.look;
						if (!l.known) continue;
						if (l.spec) look_spec++;
						if (l.env) look_env++;
						if (l.parallax) look_parallax++;
						if (l.model_space) look_msn++;
						if (l.facegen) look_facegen++;
						if (l.tint) look_tint++;
						if (l.rim) look_rim++;
						if (l.soft) look_soft++;
						if (l.backlight || l.backlight_power > 0) look_back++;
						if (l.palette) look_palette++;
						if (l.f76_pbr) look_f76++;
						if (l.sf_emit) look_sf_emit++;
						if (l.emit) look_emit++;
					}
					// Starfield: how its materials say the parts are seen through
					foreach (&part : m.parts)
					{
						if (!part.starfield_alpha) continue;
						sf_parts++;
						if (part.alpha_test) sf_test++;
						if (part.alpha_blend) sf_blend++;
						if (part.alpha_blend && part.alpha_add) sf_add++;
						bool effect_blend = part.alpha_settings().vertex_blend;
						if (effect_blend) sf_vertex_blend++;
						if (part.vertex_channel && !effect_blend) sf_vertex_alpha++;
						if (part.vertex_channel && sf_vertex_alpha + sf_vertex_blend <= 8)
						{
							io::fprintfn(&out, "  vertex %s %s: %s (channel %d, test %s ref %d, blend %s add %s, transparency %s)", effect_blend ? "blend" : "alpha", name, part.material, part.vertex_channel, part.alpha_test, part.alpha_ref, part.alpha_blend, part.alpha_add, part.transparency)!!;
						}
					}
					if (only.len)
					{
						foreach (&part : m.parts)
						{
							uint under, total;
							if (part.image >= 0)
							{
								Picture* pic = &m.images[part.image];
								for (sz k = 3; k < pic.rgba.len; k += 4)
								{
									total++;
									if (pic.rgba[k] < part.alpha_ref) under++;
								}
							}
							io::fprintfn(&out, "  %s: %s / %s: test %s (ref %d) blend %s from material %s; %d of %d texels under", name, part.texture, part.material, part.alpha_test, part.alpha_ref, part.alpha_blend, part.material_alpha, under, total)!!;
						}
					}
					if (models_looked <= bench) time_lit_render(&out, name, &m);
					if (models_looked == 1 && (env::tget_var("BAM_NIF_SHOT") ?? "").len) save_shots(&m);
					wanted += w;
					found += f;
					if (f < w && shown++ < 40)
					{
						foreach (&part : m.parts)
						{
							if (part.key().len && part.image < 0) io::fprintfn(&out, "  %s: texture not found: %s", name, part.key())!!;
						}
					}
				}
				m.free();
			};
		}
		io::fprintfn(&out, "%s: %d read (%d partly), %d without triangles, %d failed, %d triangles, %d .mesh files not found", path, ok, partial, empty, failed, tris, missing_geometry)!!;
		io::fprintfn(&out, "  %d models with vertex colours; materials tint %d parts by them by multiplying, %d by mixing", vertex_coloured, tint_multiply, tint_lerp)!!;
		io::fprintfn(&out, "  %d shapes, %d name a texture; %d models' textures looked for: %d of %d found, and %d lighting maps", parts, named, models_looked, found, wanted, maps)!!;
		io::fprintfn(&out, "  effects: %d parts, %d with a colour other than white, %d adding their light, %d with falloff; %d see-through parts thinned by their material's alpha", effects, effects_coloured, effects_added, effects_falloff, thinned)!!;
		io::fprintfn(&out, "  .bgem effect materials: %d read (%d with falloff), %d not", bgem_read, bgem_falloff, bgem_bad)!!;
		io::fprintfn(&out, "  alpha: %d parts tested, %d blended in the models; %d material files read (%d unreadable): %d tested, %d blended, %d differ from the model, %d test thresholds differ", nif_test, nif_blend, materials_read, bad_materials, mat_test, mat_blend, mat_differ, ref_differ)!!;
		DString kinds;
		kinds.init(tmem);
		foreach (kind : LightMap::values)
		{
			if (kind_named[kind.ordinal] || kind_found[kind.ordinal]) kinds.appendf(" %s %d/%d", kind, kind_found[kind.ordinal], kind_named[kind.ordinal]);
		}
		io::fprintfn(&out, "  maps given/named by the model:%s", kinds.str_view())!!;
		io::fprintfn(&out, "  looks: highlight %d, environment %d, parallax %d, model space normals %d, faces %d, tint %d, rim %d, soft %d, back light %d, palette %d, emissive %d, Fallout 76 PBR %d, Starfield emission %d", look_spec, look_env, look_parallax, look_msn, look_facegen, look_tint, look_rim, look_soft, look_back, look_palette, look_emit, look_f76, look_sf_emit)!!;
		if (sf_parts) io::fprintfn(&out, "  Starfield materials: %d parts, %d tested, %d blended (%d adding), %d thinned by a vertex colour channel, %d effects blending their vertex colours", sf_parts, sf_test, sf_blend, sf_add, sf_vertex_alpha, sf_vertex_blend)!!;
		if (related_models) io::fprintfn(&out, "  %d models' files collected: %d found, %d not found", related_models, related_found, related_missing)!!;
		foreach (s : skips) io::fprintfn(&out, "  passed over: %s %s ×%d", s.what, s.type, s.count)!!;
		foreach (s : skips) free(s.type);
		skips.clear();
	}
}

<* How long the large preview takes to light `m` at 1200 × 800, on one thread and on the pool's. *>
struct SkipCount
{
	String what;
	String type;
	int count;
}
List{SkipCount} skips;

fn void count_skip(String what, String type)
{
	foreach (&s : skips)
	{
		if (s.what == what && s.type == type)
		{
			s.count++;
			return;
		}
	}
	skips.push({ what, type.copy(mem), 1 });
}

<* BAM_NIF_SHOT: the model drawn lit at 600 × 400, with and without its vertex colours: raw RGBA in build/shot_vc.rgba and build/shot_plain.rgba. *>
fn void save_shots(Mesh* m)
{
	m.compute_shading();
	meshes::Bounds b = meshes::bounds(m);
	char[] px = alloc::new_array(tmem, char, 600 * 400 * 4);
	meshes::Shading shading = m.pbr ? meshes::Shading.PBR : meshes::Shading.LIT;
	meshes::render_rect(m, &b, meshes::default_view(), 600, 400, px, { 0.2f, 0.2f, 0.2f }, 2, shading);
	file::save("build/shot_vc.rgba", px)!!;
	List{char} keep;
	keep.init(tmem);
	keep.push_all(m.col.array_view());
	m.col.clear();
	meshes::render_rect(m, &b, meshes::default_view(), 600, 400, px, { 0.2f, 0.2f, 0.2f }, 2, shading);
	file::save("build/shot_plain.rgba", px)!!;
	m.col.push_all(keep.array_view());
}

fn void time_lit_render(File* out, String name, Mesh* m)
{
	m.compute_shading();
	meshes::Bounds b = meshes::bounds(m);
	char[] px = alloc::new_array(tmem, char, 1200 * 800 * 4);
	meshes::Shading shading = m.pbr ? meshes::Shading.PBR : meshes::Shading.LIT;
	uint pool_threads = (uint)threading::pool().worker_count();
	io::fprintf(out, "  %s (%d triangles, %s):", name, m.triangle_count(), shading)!!;
	foreach (threads : (uint[2]){ 1, pool_threads })
	{
		for (uint samples = 1; samples <= 2; samples++)
		{
			Clock start = clock::now();
			for (int k = 0; k < 3; k++) meshes::render_rect(m, &b, meshes::default_view(), 1200, 800, px, { 1, 1, 1 }, samples, shading, threads);
			double ms = (double)(long)start.to_now() / 3e6;
			io::fprintf(out, " %d thr %dx %.1f ms;", threads, samples, ms)!!;
		}
	}
	io::fprintn(out, "")!!;
}

struct ScanFiles
{
	String dir;
	Archive* own;
}

fn bool scan_exists(void* ctx, String path)
{
	ScanFiles* f = ctx;
	for (sz i = 0; i < f.own.len(); i++) if (f.own.entries[i].path == path) return true;
	sz index;
	return @ok(meshes::locate_file(path, f.dir, &index));
}

fn char[]? scan_read(void* ctx, String path)
{
	ScanFiles* f = ctx;
	return meshes::find_file(path, f.dir, f.own);
}

fn void normalizes_texture_paths() @test
{
	assert(meshes::normalize_texture_path("Textures\\Armor\\Iron.DDS") == "textures\\armor\\iron.dds");
	assert(meshes::normalize_texture_path("armor/iron.dds") == "textures\\armor\\iron.dds", "textures\\ in front");
	assert(meshes::normalize_texture_path("Data\\Textures\\a.dds") == "textures\\a.dds");
	assert(meshes::normalize_texture_path("\\textures\\a.dds") == "textures\\a.dds");
	assert(meshes::normalize_texture_path("Tx_Wood.TGA") == "textures\\tx_wood.dds", "Morrowind names a .tga; the game loads the .dds");
	assert(meshes::normalize_texture_path("a.b\\c") == "textures\\a.b\\c.dds");
}

<* A quad seen from above, its texture red on the left half and see-through green on the right. *>
fn Mesh textured_quad(bool alpha_test)
{
	Mesh m;
	m.init(mem);
	float[12] p = { -1, -1, 0,  1, -1, 0,  1, 1, 0,  -1, 1, 0 };
	float[8] uv = { 0, 0,  1, 0,  1, 1,  0, 1 };
	foreach (f : p) m.pos.push(f);
	foreach (f : uv) m.uv.push(f);
	foreach (uint i : { 0, 1, 2, 0, 2, 3 }) m.tris.push(i);
	m.parts.push({ .first_tri = 0, .tri_count = 2, .texture = "t.dds".copy(mem), .alpha_test = alpha_test, .alpha_ref = 128, .image = -1 });
	char[] px = mem::new_array(char, 2 * 4);
	px[0:4] = (char[4]){ 255, 0, 0, 255 }[..];
	px[4:4] = (char[4]){ 0, 255, 0, 0 }[..];
	m.attach("t.dds", { px, 2, 1 });
	return m;
}

fn void renders_textures_and_alpha_test() @test
{
	foreach (bool cut : { false, true })
	{
		Mesh m = textured_quad(cut);
		defer m.free();
		meshes::Bounds b = meshes::bounds(&m);
		char[] px = alloc::new_array(tmem, char, 64 * 64 * 4);
		// from straight above, turned so +X is to the right: yaw π, pitch π/2
		meshes::render(&m, &b, meshes::turntable((float)math::PI, (float)math::PI / 2 - 0.001f), 64, px, { 1, 1, 1 });
		sz left = (32 * 64 + 20) * 4;
		sz right = (32 * 64 + 44) * 4;
		assert(px[left + 3] == 255 && px[left] > 60 && px[left + 1] < 10, "the left half is red: %s %s %s", px[left], px[left + 1], px[left + 3]);
		if (cut)
		{
			assert(px[right + 3] == 0, "alpha test cuts the right half out");
		}
		else
		{
			assert(px[right + 3] == 255 && px[right + 1] > 60 && px[right] < 10, "the right half is green");
		}
	}
}

fn void turns_freely_and_draws_any_size() @test
{
	meshes::View v = meshes::default_view();
	for (int i = 0; i < 500; i++) v.turn(0.03f, -0.02f);
	// still a rotation: unit rows, at right angles
	for (int r = 0; r < 3; r++)
	{
		float len = v.rot[r * 3] * v.rot[r * 3] + v.rot[r * 3 + 1] * v.rot[r * 3 + 1] + v.rot[r * 3 + 2] * v.rot[r * 3 + 2];
		assert(near(len, 1), "row %d: %s", r, len);
	}
	assert(near(v.rot[0] * v.rot[3] + v.rot[1] * v.rot[4] + v.rot[2] * v.rot[5], 0));

	Mesh m = textured_quad(false);
	defer m.free();
	meshes::Bounds b = meshes::bounds(&m);
	char[] px = alloc::new_array(tmem, char, 80 * 40 * 4);
	meshes::View top = meshes::turntable((float)math::PI, (float)math::PI / 2 - 0.001f);
	meshes::render_rect(&m, &b, top, 80, 40, px, { 1, 1, 1 }, 1);
	assert(px[(20 * 80 + 40) * 4 + 3] == 255, "the middle is drawn");
	assert(px[(20 * 80 + 5) * 4 + 3] == 0, "a wide image keeps the model round: its sides stay empty");
	// moved right by a quarter of the height, zoomed out: the middle-left is empty now
	top.pan_x = 0.75f;
	top.zoom = 0.5f;
	meshes::render_rect(&m, &b, top, 80, 40, px, { 1, 1, 1 }, 2);
	assert(px[(20 * 80 + 40) * 4 + 3] == 0 && px[(20 * 80 + 70) * 4 + 3] == 255, "panned to the right");
}

// ---------------------------------------------------------------- lighting (the large preview)

fn void computes_smooth_normals_and_tangents() @test
{
	Mesh m = textured_quad(false);
	defer m.free();
	m.compute_shading();
	assert(m.nrm.len() == 12 && m.tan.len() == 16);
	for (sz i = 0; i < 4; i++)
	{
		assert(near(m.nrm[i * 3], 0) && near(m.nrm[i * 3 + 1], 0) && near(m.nrm[i * 3 + 2], 1), "the quad faces +Z");
		assert(near(m.tan[i * 4], 1) && near(m.tan[i * 4 + 1], 0), "U runs along +X");
		assert(m.tan[i * 4 + 3] == 1, "V runs along +Y: no mirroring");
	}
}

<* The middle pixel of the quad seen from above, lit. *>
fn char[4] lit_middle(Mesh* m, meshes::Shading shading)
{
	meshes::Bounds b = meshes::bounds(m);
	char[] px = alloc::new_array(tmem, char, 32 * 32 * 4);
	meshes::render_rect(m, &b, meshes::turntable((float)math::PI, (float)math::PI / 2 - 0.001f), 32, 32, px, { 1, 1, 1 }, 1, shading);
	sz o = (16 * 32 + 8) * 4;     // the red, left half
	char[4] out;
	out[..] = px[o:4];
	return out;
}

fn Picture one_pixel(char r, char g, char b)
{
	char[] px = mem::new_array(char, 4);
	px[0] = r;
	px[1] = g;
	px[2] = b;
	px[3] = 255;
	return { px, 1, 1 };
}

fn void lights_models_with_their_normal_maps() @test
{
	Mesh m = textured_quad(false);
	defer m.free();
	char[4] flat = lit_middle(&m, FLAT);
	char[4] without = lit_middle(&m, LIT);
	assert(without[..] == flat[..], "no normals computed: drawn flat");
	m.compute_shading();
	char[4] lit = lit_middle(&m, LIT);
	assert(lit[3] == 255 && lit[0] > 100 && lit[1] < lit[0], "lit, still red: %s %s %s", lit[0], lit[1], lit[2]);

	// a normal map bending the surface toward the key light (up and left on screen) brightens it
	m.attach_map("t.dds", NORMAL, one_pixel(51, 204, 255));
	char[4] toward = lit_middle(&m, LIT);
	m.parts[0].normal_map = 0;
	m.attach_map("t.dds", NORMAL, one_pixel(204, 51, 255));
	char[4] away = lit_middle(&m, LIT);
	assert(toward[0] > away[0] + 20, "the normal map counts: %s against %s", toward[0], away[0]);
}

fn void lights_starfield_models_physically() @test
{
	Mesh m = textured_quad(false);
	defer m.free();
	m.pbr = true;
	m.compute_shading();
	m.attach_map("t.dds", ROUGHNESS, one_pixel(150, 0, 0));
	m.attach_map("t.dds", METALNESS, one_pixel(0, 0, 0));
	char[4] plastic = lit_middle(&m, PBR);
	m.parts[0].metal_map = 0;
	m.attach_map("t.dds", METALNESS, one_pixel(255, 0, 0));
	char[4] metal = lit_middle(&m, PBR);
	assert(plastic[3] == 255 && metal[3] == 255);
	assert(plastic[0] > plastic[1] && metal[0] > metal[1], "both keep their red");
	assert(plastic[0] != metal[0] || plastic[1] != metal[1], "metalness counts");
}

<* One job a worker, each waiting for all: done only when every worker has finished what it took before. *>
struct Barrier
{
	Atomic{int} arrived;
	int count;
}

fn void barrier_job(void* ctx, sz unused)
{
	Barrier* b = ctx;
	b.arrived.add(1);
	while (b.arrived.load() < b.count) (void)thread::sleep_ms(1);
}

<* Waits until `p` has run every job given to it so far (band jobs that came too late to draw still free their share). *>
fn void wait_idle(TaskPool* p)
{
	Barrier b = { .count = p.worker_count() };
	Batch batch;
	batch.init();
	defer batch.destroy();
	for (int i = 0; i < b.count; i++) p.submit(&barrier_job, &b, 0, &batch);
	batch.wait();
}

fn void draws_the_same_in_bands() @test
{
	// a pool of this test's own: the app's lives as long as the process (the leak check would count it)
	TaskPool own;
	own.init();
	threading::global_pool = &own;
	defer
	{
		wait_idle(&own);   // band jobs that came too late to draw still free their share
		threading::global_pool = null;
		own.destroy();
	}
	Mesh m = textured_quad(false);
	defer m.free();
	m.compute_shading();
	m.attach_map("t.dds", NORMAL, one_pixel(51, 204, 255));
	meshes::Bounds b = meshes::bounds(&m);
	meshes::View view = meshes::turntable(0.7f, 0.5f);   // edges cross the bands at a slant
	uint w = 77;
	uint h = 53;
	sz bytes = (sz)w * h * 4;
	char[] one = alloc::new_array(tmem, char, bytes);
	char[] many = alloc::new_array(tmem, char, bytes);
	foreach (meshes::Shading shading : { FLAT, LIT, PBR })
	{
		for (uint samples = 1; samples <= 2; samples++)
		{
			meshes::render_rect(&m, &b, view, w, h, one, { 1, 1, 1 }, samples, shading, 1);
			assert(one[(27 * 77 + 38) * 4 + 3] != 0, "the model is drawn");
			foreach (uint threads : { 2, 3, 8 })
			{
				many[..] = 7;
				meshes::render_rect(&m, &b, view, w, h, many, { 1, 1, 1 }, samples, shading, threads);
				assert(many[..] == one[..], "%s, %s samples, %s threads: the same pixels", shading, samples, threads);
			}
		}
	}
}

// ---------------------------------------------------------------- alpha (both previews)

<* The middle pixel of `m` seen from above, flat or lit. *>
fn char[4] middle_pixel(Mesh* m, meshes::Shading shading, uint samples = 1)
{
	meshes::Bounds b = meshes::bounds(m);
	char[] px = alloc::new_array(tmem, char, 32 * 32 * 4);
	meshes::render_rect(m, &b, meshes::turntable((float)math::PI, (float)math::PI / 2 - 0.001f), 32, 32, px, { 0, 0, 1 }, samples, shading);
	char[4] out;
	out[..] = px[(16 * 32 + 16) * 4:4];
	return out;
}

<* A quad (z = `z`) as one part, in one colour with `alpha`, or plain (alpha 0: no texture). *>
fn void add_quad(Mesh* m, float z, char[4] rgba, bool blend)
{
	uint base = (uint)m.vertex_count();
	float[12] p = { -1, -1, z,  1, -1, z,  1, 1, z,  -1, 1, z };
	float[8] uv = { 0, 0,  1, 0,  1, 1,  0, 1 };
	foreach (f : p) m.pos.push(f);
	foreach (f : uv) m.uv.push(f);
	uint first = (uint)m.triangle_count();
	foreach (uint i : { 0, 1, 2, 0, 2, 3 }) m.tris.push(base + i);
	String name = string::format(mem, "q%d.dds", base);
	m.parts.push({ .first_tri = first, .tri_count = 2, .texture = name, .alpha_blend = blend, .image = -1 });
	if (!rgba[3]) return;
	char[] px = mem::new_array(char, 4);
	px[..] = rgba[..];
	m.attach(name, { px, 1, 1 });
}

fn void blends_see_through_parts() @test
{
	foreach (meshes::Shading shading : { FLAT, LIT })
	{
		// alone: half see-through over nothing
		Mesh glass;
		glass.init(mem);
		defer glass.free();
		add_quad(&glass, 0, { 255, 0, 0, 128 }, true);
		glass.compute_shading();
		char[4] alone = middle_pixel(&glass, shading);
		assert(alone[3] == 128 && alone[0] > 100 && alone[2] < 20, "%s: half see-through red: %s", shading, alone);
		char[4] smooth = middle_pixel(&glass, shading, 2);
		assert(smooth[3] == 128 && smooth[0] == alone[0], "%s: averaged by alpha: %s", shading, smooth);

		// over a solid blue part, though listed first: drawn after it, mixed with it
		Mesh both;
		both.init(mem);
		defer both.free();
		add_quad(&both, 0.5f, { 255, 0, 0, 128 }, true);
		add_quad(&both, 0, { 0, 0, 255, 255 }, false);
		both.compute_shading();
		char[4] mixed = middle_pixel(&both, shading);
		assert(mixed[3] == 255 && mixed[0] > 50 && mixed[2] > 50, "%s: red over blue: %s", shading, mixed);

		// behind the solid part: hidden
		Mesh behind;
		behind.init(mem);
		defer behind.free();
		add_quad(&behind, -0.5f, { 255, 0, 0, 128 }, true);
		add_quad(&behind, 0, { 0, 0, 255, 255 }, false);
		behind.compute_shading();
		char[4] hidden = middle_pixel(&behind, shading);
		assert(hidden[0] < 20 && hidden[2] > 50, "%s: the solid part hides it: %s", shading, hidden);
	}
}

<* A part's material alpha (its transparency) thins its texture's alpha. *>
fn void thins_parts_by_their_material_alpha() @test
{
	foreach (meshes::Shading shading : { FLAT, LIT })
	{
		Mesh m;
		m.init(mem);
		defer m.free();
		add_quad(&m, 0, { 255, 0, 0, 200 }, true);
		m.parts[0].transparency = 0.5f;
		m.compute_shading();
		char[4] px = middle_pixel(&m, shading);
		assert(px[3] == 100, "%s: 200 × 0.5: %s", shading, px);
	}
}

<*
 Fallout 3: a shape under a BSDamageStage (a node type whose name doesn't
 say so), with a NiMaterialProperty's alpha and a BSShaderNoLightingProperty
 (an effect: its glow texture and falloff).
*>
fn void reads_fallout3_effects_and_material_alpha() @test
{
	bin::Writer root = writer();
	node(&root, 34, { 1 }, { 0, 0, 0 });
	bin::Writer stage = writer();
	node(&stage, 34, { 2 }, { 0, 0, 3 });
	bin::Writer shape = writer();
	av(&shape, 34, { 0, 0, 0 }, props: { 4, 5 });
	shape.u32(3);                        // data
	shape.u32(uint::max);                // skin
	bin::Writer data = writer();
	data.u32(0);
	data.u16(3);
	data.u8(1);                          // keep
	data.u8(0);                          // compress
	data.u8(1);
	foreach (float f : { 0, 0, 0, 1, 0, 0, 0, 1, 0 }) f32(&data, f);
	data.u16(1);                         // one UV set
	data.u8(0);                          // normals
	data.zeros(16);
	data.u8(0);                          // colours
	data.zeros(3 * 8);
	data.u16(0);
	data.u32(uint::max);
	data.u16(1);
	data.u32(3);
	data.u8(1);
	foreach (ushort i : { 0, 1, 2 }) data.u16(i);
	data.u16(0);

	bin::Writer material = writer();
	material.u32(0);
	material.u32(0);
	material.u32(uint::max);
	material.zeros(28);                  // specular, emissive, glossiness
	f32(&material, 0.25f);               // alpha
	f32(&material, 1);                   // emissive multiple

	bin::Writer glow = writer();
	glow.u32(0);
	glow.u32(0);
	glow.u32(uint::max);
	glow.u16(0);                         // NiShadeProperty flags
	glow.zeros(12);                      // shader type, flags 1 and 2
	f32(&glow, 1);                       // environment map scale
	glow.u32(3);                         // clamp mode
	String tex = "textures/effects/glow.dds";
	glow.u32((uint)tex.len);
	glow.bytes(tex);
	foreach (float f : { 0.9f, 0.1f, 1.0f, 0.2f }) f32(&glow, f);

	char[] file = nif(11, 34, { "NiNode", "BSDamageStage", "NiTriShape", "NiTriShapeData", "NiMaterialProperty", "BSShaderNoLightingProperty" },
		{ 0, 1, 2, 3, 4, 5 }, { root.view(), stage.view(), shape.view(), data.view(), material.view(), glow.view() });
	Mesh m = meshes::load(file, mem)!!;
	defer m.free();
	assert(m.triangle_count() == 1 && m.parts.len() == 1, "the damage stage's shape is read: %d triangles", m.triangle_count());
	assert_vertex(&m, 1, 1, 0, 3);
	Part* p = &m.parts[0];
	assert(p.texture == tex, "glow texture: %s", p.texture);
	assert(p.effect && p.falloff, "an effect with falloff");
	assert(near(p.falloff_params[0], 0.9f) && near(p.falloff_params[3], 0.2f), "falloff: %s", p.falloff_params);
	assert(near(p.transparency, 0.75f), "material alpha 0.25: %s", p.transparency);
}

<* Vertex colours tint the texture (and the lit surface); their alpha thins see-through parts. *>
fn void tints_by_vertex_colours() @test
{
	foreach (meshes::Shading shading : { FLAT, LIT })
	{
		Mesh m;
		m.init(mem);
		defer m.free();
		add_quad(&m, 0, { 255, 255, 255, 255 }, true);
		for (int i = 0; i < 4; i++) m.col.push_all((char[]){ 255, 0, 0, 128 });
		m.compute_shading();
		char[4] px = middle_pixel(&m, shading);
		assert(px[0] > 100 && px[1] < 10 && px[2] < 10 && px[3] == 128, "%s: red, half see-through: %s", shading, px);
	}
}

<* Starfield's ways: unused, mixed towards the vertex colour by its alpha, or multiplied (alpha untouched). *>
fn void tints_by_starfield_vertex_use() @test
{
	foreach (meshes::VertexUse use : { NONE, LERP, MULTIPLY })
	{
		Mesh m;
		m.init(mem);
		defer m.free();
		add_quad(&m, 0, { 255, 255, 255, 255 }, false);
		m.parts[0].vertex_use = use;
		for (int i = 0; i < 4; i++) m.col.push_all((char[]){ 255, 0, 0, 128 });
		char[4] px = middle_pixel(&m, FLAT);
		switch (use)
		{
			case NONE: assert(px[1] > 100 && px[1] == px[0], "unused: %s", px);
			case LERP: assert(px[0] > px[1] && px[1] > 40, "half way to red: %s", px);
			default: assert(px[0] > 100 && px[1] < 10 && px[3] == 255, "red, alpha kept: %s", px);
		}
	}
}

<*
 Starfield materials: alpha from the vertex alpha (no opacity map; the
 texture's is left out) times the vertex colour channel they name; effects
 blending their vertex colours take colour and alpha from them.
*>
fn void thins_starfield_parts_by_their_vertex_colours() @test
{
	foreach (int kind : { 0, 1, 2 })
	{
		Mesh m;
		m.init(mem);
		defer m.free();
		add_quad(&m, 0, { 255, 255, 255, 255 }, false);
		m.parts[0].vertex_use = NONE;
		for (int i = 0; i < 4; i++) m.col.push_all((char[]){ 255, 64, 0, 128 });
		switch (kind)
		{
			case 0: m.set_alpha("", { .blend = true, .starfield = true, .vertex_channel = 2 });
			case 1: m.set_alpha("", { .blend = true, .test = true, .ref = 2, .starfield = true, .vertex_channel = 4, .vertex_blend = true });
			default: m.set_alpha("", { .test = true, .ref = 129, .starfield = true });
		}
		foreach (meshes::Shading shading : { FLAT, LIT })
		{
			char[4] px = middle_pixel(&m, shading);
			switch (kind)
			{
				case 0: assert(px[3] >= 30 && px[3] <= 34 && px[1] == px[0], "vertex alpha × green, colour kept: %s", px);
				case 1: assert(px[3] >= 62 && px[3] <= 66 && px[0] > 2 * px[1] && px[2] == 0, "colour and alpha × the vertex colour: %s", px);
				default: assert(px[3] == 0, "cut out by the vertex alpha: %s", px);
			}
		}
	}
}

<* A Fallout 3 shape's vertex colours are kept, unless a NiVertexColorProperty says to leave them out. *>
fn void reads_vertex_colours() @test
{
	foreach (bool off : { false, true })
	{
		bin::Writer root = writer();
		node(&root, 34, { 1 }, { 0, 0, 0 });
		bin::Writer shape = writer();
		av(&shape, 34, { 0, 0, 0 }, props: off ? (int[]){ 3 } : (int[]){});
		shape.u32(2);
		shape.u32(uint::max);
		bin::Writer data = writer();
		data.u32(0);
		data.u16(3);
		data.u16(0);
		data.u8(1);
		foreach (float f : { 0, 0, 0, 1, 0, 0, 0, 1, 0 }) f32(&data, f);
		data.u16(0);                         // no UVs
		data.u8(0);                          // normals
		data.zeros(16);
		data.u8(1);                          // colours
		for (int i = 0; i < 3; i++) foreach (float f : { 0.0f, 1.0f, 0.0f, 0.5f }) f32(&data, f);
		data.u16(0);
		data.u32(uint::max);
		data.u16(1);
		data.u32(3);
		data.u8(1);
		foreach (ushort i : { 0, 1, 2 }) data.u16(i);
		data.u16(0);
		bin::Writer vcp = writer();
		vcp.u32(0);
		vcp.u32(0);
		vcp.u32(uint::max);
		vcp.u16(1 << 4 | 1 << 3);            // vertex mode: emissive (not drawn as colour)
		char[] file = nif(11, 34, { "NiNode", "NiTriShape", "NiTriShapeData", "NiVertexColorProperty" },
			{ 0, 1, 2, 3 }, { root.view(), shape.view(), data.view(), vcp.view() });
		Mesh m = meshes::load(file, mem)!!;
		defer m.free();
		if (off)
		{
			assert(m.col.len() == 0, "left out: %d", m.col.len());
		}
		else
		{
			assert(m.col.len() == 12 && m.col[0] == 0 && m.col[1] == 255 && m.col[3] == 128, "green, half alpha: %s", m.col.array_view());
		}
	}
}

fn void cuts_out_by_the_opacity_map() @test
{
	foreach (meshes::Shading shading : { FLAT, PBR })
	{
		Mesh m;
		m.init(mem);
		defer m.free();
		m.pbr = true;
		add_quad(&m, 0, { 200, 200, 200, 255 }, false);
		m.compute_shading();
		assert(middle_pixel(&m, shading)[3] == 255, "drawn without one");
		m.attach_map("q0.dds", OPACITY, one_pixel(0, 0, 0));
		assert(m.parts[0].alpha_test && m.parts[0].alpha_ref == 128, "an opacity map cuts out at 0.5");
		assert(middle_pixel(&m, shading)[3] == 0, "%s: cut out where the map is dark", shading);
		m.parts[0].opacity_map = 0;
		m.attach_map("q0.dds", OPACITY, one_pixel(255, 0, 0));
		assert(middle_pixel(&m, shading)[3] == 255, "%s: kept where it is light", shading);
	}
}

// ---------------------------------------------------------------- effects (BSEffectShaderProperty)

fn void draws_effects_unlit_and_tinted() @test
{
	foreach (meshes::Shading shading : { FLAT, LIT })
	{
		// unlit: its texture times its colour, as bright from any side
		Mesh m;
		m.init(mem);
		defer m.free();
		add_quad(&m, 0, { 255, 255, 255, 255 }, false);
		m.parts[0].effect = true;
		m.parts[0].effect_color = { 0, 2, 0.5f, 1 };   // over 1: clamped
		m.compute_shading();
		char[4] px = middle_pixel(&m, shading);
		assert(px[0] == 0 && px[1] == 255 && px[2] == 128 && px[3] == 255, "%s: green, half blue, unlit: %s", shading, px);

		// a glow adds its light to what is behind it
		Mesh glow;
		glow.init(mem);
		defer glow.free();
		add_quad(&glow, 0.5f, { 255, 0, 0, 255 }, true);
		glow.parts[0].effect = true;
		glow.parts[0].effect_color = { 1, 1, 1, 1 };
		glow.parts[0].alpha_add = true;
		add_quad(&glow, 0, { 0, 0, 200, 255 }, false);
		glow.parts[1].effect = true;            // the blue too: unlit, so the sum is exact
		glow.parts[1].effect_color = { 1, 1, 1, 1 };
		glow.compute_shading();
		char[4] sum = middle_pixel(&glow, shading);
		assert(sum[0] == 255 && sum[2] == 200 && sum[3] == 255, "%s: red added to blue: %s", shading, sum);

		// falloff: seen straight on at full opacity; past the stop angle, gone
		Mesh fade;
		fade.init(mem);
		defer fade.free();
		add_quad(&fade, 0, { 255, 255, 255, 255 }, true);
		fade.parts[0].effect = true;
		fade.parts[0].effect_color = { 1, 1, 1, 1 };
		fade.parts[0].falloff = true;
		fade.parts[0].falloff_params = { 0.9f, 0.5f, 1, 0 };
		fade.compute_shading();
		assert(middle_pixel(&fade, shading)[3] == 255, "%s: straight on, opaque", shading);
		fade.parts[0].falloff_params = { 1.5f, 1.2f, 1, 0 };   // even straight on is past the stop angle
		assert(middle_pixel(&fade, shading)[3] == 0, "%s: faded out", shading);
	}
}
