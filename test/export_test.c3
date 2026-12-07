module bam_export_tests;
import std::io, std::io::file, std::io::path, std::os::env, std::collections::list;
import bam::meshes, bam::textures, bam::formats::codec;

fn uint be32(char[] d, sz at) => (uint)d[at] << 24 | (uint)d[at + 1] << 16 | (uint)d[at + 2] << 8 | (uint)d[at + 3];
fn uint le32(char[] d, sz at) => (uint)d[at] | (uint)d[at + 1] << 8 | (uint)d[at + 2] << 16 | (uint)d[at + 3] << 24;

fn void crc_matches_the_standard() @test
{
	assert(textures::crc32((char[])"123456789") == 0xCBF43926);
}

fn void png_keeps_pixels_and_alpha() @test
{
	@pool()
	{
		textures::Image img = textures::image_new(3, 2, tmem);
		foreach (i, &c : img.px) *c = (char)(i * 37);
		for (sz p = 3; p < img.px.len; p += 4) img.px[p] = 255;
		img.px[7] = 0;   // one transparent pixel
		char[] png = textures::encode_png(&img, tmem)!!;
		assert(png[1:3] == (char[])"PNG");
		assert(be32(png, 16) == 3 && be32(png, 20) == 2 && png[25] == 6, "RGBA");
		// the IDAT chunk follows IHDR (8 + 25 bytes)
		sz n = be32(png, 33);
		assert(png[37:4] == (char[])"IDAT");
		assert(textures::crc32(png[37 : n + 4]) == be32(png, 41 + n), "chunk CRC");
		char[] raw = codec::zlib_decompress(tmem, png[41 : n], (sz)(3 * 4 + 1) * 2)!!;
		// undo the filters (Sub / Up) and compare
		char[] prev = mem::talloc_array(char, 12);
		prev[..] = 0;
		for (int y = 0; y < 2; y++)
		{
			char f = raw[y * 13];
			char[] line = raw[y * 13 + 1 : 12];
			for (int i = 0; i < 12; i++)
			{
				if (f == 1) line[i] += i >= 4 ? line[i - 4] : 0;
				if (f == 2) line[i] += prev[i];
			}
			assert(line == img.px[y * 12 : 12], "row %d", y);
			prev[..] = line[..];
		}
		char[] rgb = textures::encode_png(&img, tmem, false)!!;
		assert(rgb[25] == 2, "keep_alpha false: RGB");
	};
}

<* A quad (two triangles) in two parts, with a 2 × 2 texture on the first. *>
fn Mesh quad()
{
	Mesh m;
	m.init(mem);
	float[*] pos = { 0, 0, 0,  10, 0, 0,  10, 0, 20,  0, 0, 20 };
	float[*] uv = { 0, 1,  1, 1,  1, 0,  0, 0 };
	uint[*] tris = { 0, 1, 2,  0, 2, 3 };
	m.pos.push_all(&pos);
	m.uv.push_all(&uv);
	m.tris.push_all(&tris);
	m.parts.push({ .first_tri = 0, .tri_count = 1, .texture = "textures\\test\\wall.dds", .image = 0 });
	m.parts.push({ .first_tri = 1, .tri_count = 1, .texture = "textures\\test\\glass.dds", .image = -1, .alpha_blend = true });
	char[] px = mem::new_array(char, 16);
	px[..] = 200;
	m.images.push({ px, 2, 2 });
	return m;
}

fn void quad_free(Mesh* m)
{
	m.parts.clear();   // their strings are literals, not the mesh's (the picture is: freed with it)
	m.free();
}

fn String temp_out(String name)
{
	String dir = string::tformat("%s\\bam_export_test\\%s", env::tget_var("TEMP") ?? ".", name);
	(void)path::mkdir(dir, true);
	return dir;
}

fn void obj_names_parts_and_textures() @test
{
	@pool()
	{
		Mesh m = quad();
		defer quad_free(&m);
		ExportNames names;
		names.init(mem);
		defer names.free();
		String dir = temp_out("obj");
		meshes::export_model(&m, dir, "quad", OBJ, 1, &names)!!;
		String obj = (String)file::load(tmem, string::tformat("%s\\quad.obj", dir))!!;
		String mtl = (String)file::load(tmem, string::tformat("%s\\quad.mtl", dir))!!;
		assert(obj.contains("mtllib quad.mtl"));
		assert(obj.contains("o wall") && obj.contains("usemtl glass"));
		assert(obj.contains("v 10.00000 20.00000 -0.00000") || obj.contains("v 10.00000 20.00000 0.00000"), "Z up becomes Y up");
		assert(obj.contains("vt 1.00000 0.00000"), "V flipped");
		assert(obj.contains("f 1/1/1 2/2/2 3/3/3") && obj.contains("f 1/1/1 3/3/3 4/4/4"));
		assert(mtl.contains("newmtl wall") && mtl.contains("map_Kd textures/wall.png"));
		assert(!mtl.contains("map_d textures/wall.png"), "an opaque part has no alpha map");
		assert(file::is_file(string::tformat("%s\\textures\\wall.png", dir)));
		assert(names.written == 1);
	};
}

fn void fbx_records_nest_and_end() @test
{
	@pool()
	{
		Mesh m = quad();
		defer quad_free(&m);
		ExportNames names;
		names.init(mem);
		defer names.free();
		String dir = temp_out("fbx");
		meshes::export_model(&m, dir, "quad", FBX, 1, &names)!!;
		char[] f = file::load(tmem, string::tformat("%s\\quad.fbx", dir))!!;
		assert(f[:20] == (char[])"Kaydara FBX Binary  ");
		assert(le32(f, 23) == 7400);
		// walk the top-level records: each ends where the next begins, then a null record
		sz at = 27;
		List{String} top;
		top.init(tmem);
		while (true)
		{
			uint end = le32(f, at);
			if (!end) break;
			assert(end > at && end <= f.len);
			char len = f[at + 12];
			top.push((String)f[at + 13 : len]);
			at = end;
		}
		assert(top.len() >= 8);
		assert(top[0] == "FBXHeaderExtension");
		bool objects;
		bool connections;
		foreach (t : top)
		{
			if (t == "Objects") objects = true;
			if (t == "Connections") connections = true;
		}
		assert(objects && connections);
		// the footer: its magic closes the file
		char[*] magic = { 0xf8, 0x5a, 0x8c, 0x6a, 0xde, 0xf5, 0xd9, 0x7e, 0xec, 0xe9, 0x0c, 0xe3, 0x75, 0x8f, 0x29, 0x0b };
		assert(f[^16..] == magic[..]);
	};
}
