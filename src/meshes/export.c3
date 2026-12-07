<*
 Model export: a model read by bam::meshes written as OBJ (with its .mtl) or
 as binary FBX (7.4), for Blender, 3ds Max, Maya and the like.

 Each part of the model (one shape of the .nif, one material) becomes its
 own object with its own material, named after its texture or material.
 Positions are those the preview draws: every node transform applied, in the
 game's units. Normals are the smooth ones the preview lights with; UVs are
 flipped to the bottom-up convention of both formats; vertex colours are
 written where the model has them.

 Textures (attached at full size by load_textures / load_maps) are written as
 PNG files into a "textures" folder beside the model and named in the
 material: the colour texture, its normal map, and for see-through parts the
 colour texture again as the alpha (OBJ map_d; FBX TransparentColor). The
 colour texture of an opaque part is written without its alpha: in Bethesda's
 textures it is often a gloss mask, and importers (Blender's FBX one) make
 any alpha of a colour texture see-through. Several
 models exported together share the folder: ExportNames remembers what was
 written.

 Axes and units:
 - OBJ: Y up (the game's Z), so OBJ importers set it upright with their
   defaults. OBJ has no unit: one game unit is one OBJ unit (as NifSkope
   writes them).
 - FBX: Z up as in the game, said in its GlobalSettings, with its unit scale
   set to the game's (70 units a metre for Morrowind … Fallout 76; Starfield
   models are in metres already), so they import at their real size.
*>
module bam::meshes;
import std::io, std::io::file, std::io::path, std::collections::list, std::math;
import bam::textures, bam::formats;

enum ModelFormat : char
{
	OBJ,
	FBX,
}

fn String ModelFormat.extension(self) => self == OBJ ? "obj" : "fbx";

<* The PNG files written by one export (shared by the models it writes). *>
struct ExportNames
{
	Allocator allocator;
	List{String} keys;    // what each file is the picture of: "d|" (colour, no alpha), "da|" (with alpha) or "n|" (normal map) + the part's key
	List{String} files;   // its name in textures\, without the folder
	uint written;         // how many PNG files were written
}

fn void ExportNames.init(&self, Allocator allocator)
{
	self.allocator = allocator;
	self.keys.init(allocator);
	self.files.init(allocator);
}

fn void ExportNames.free(&self)
{
	foreach (s : self.keys) alloc::free(self.allocator, s.ptr);
	foreach (s : self.files) alloc::free(self.allocator, s.ptr);
	self.keys.free();
	self.files.free();
}

<* The file name of `key`'s picture ("" not written yet), or a new unique one made from `base`. *>
fn String ExportNames.name_for(&self, String key, String base, bool* is_new) @private
{
	foreach (i, k : self.keys)
	{
		if (k == key)
		{
			*is_new = false;
			return self.files[i];
		}
	}
	*is_new = true;
	String name = string::tformat("%s.png", base);
	for (int n = 2; ; n++)
	{
		bool taken;
		foreach (f : self.files) if (f.to_lower_tcopy() == name.to_lower_tcopy()) taken = true;
		if (!taken) break;
		name = string::tformat("%s_%d.png", base, n);
	}
	self.keys.push(key.copy(self.allocator));
	self.files.push(name.copy(self.allocator));
	return self.files[self.files.len() - 1];
}

<* A path's file name without its folder and extension, made safe for a file or object name (tmem). *>
fn String base_name(String p) @private
{
	sz start = 0;
	foreach (i, c : p) if (c == '\\' || c == '/') start = i + 1;
	String n = p[start..];
	sz? dot = n.rindex_of(".");
	if (try dot) n = n[:dot];
	char[] out = mem::talloc_array(char, n.len);
	foreach (i, c : n) out[i] = c < 32 || " \\/:*?\"<>|#".contains_char(c) ? '_' : c;
	return out.len ? (String)out : "part";
}

<* What one part is written with. *>
struct PartOut @private
{
	String name;      // object and material name (tmem, unique in the model)
	String diffuse;   // "textures/x.png" or ""
	String normal;
	bool alpha;       // see-through: its alpha cuts out or blends
}

fn void? write_picture(Picture* pic, String dir, String file, bool alpha = true) @private
{
	textures::Image img = { pic.width, pic.height, pic.rgba };
	char[] png = textures::encode_png(&img, tmem, alpha)!;
	String folder = string::tformat("%s\\textures", dir);
	if (!file::is_dir(folder)) path::mkdir(folder, true)!;
	file::save(string::tformat("%s\\%s", folder, file), png)!;
}

<* Names the parts, and writes their pictures not written yet by this export. *>
fn PartOut[]? prepare_parts(Mesh* m, String dir, ExportNames* names) @private
{
	PartOut[] outs = mem::talloc_array(PartOut, m.parts.len());
	List{String} used;
	used.init(tmem);
	foreach (i, &p : m.parts)
	{
		PartOut* o = &outs[i];
		*o = {};
		String key = p.key();
		String base = key.len ? base_name(key) : string::tformat("part%d", i);
		String name = base;
		for (int n = 2; ; n++)
		{
			bool taken;
			foreach (u : used) if (u == name) taken = true;
			if (!taken) break;
			name = string::tformat("%s_%d", base, n);
		}
		used.push(name);
		o.name = name;
		o.alpha = p.alpha_test || p.alpha_blend;
		bool fresh;
		if (p.image >= 0 && p.image < m.images.len())
		{
			// opaque parts: no alpha in the file (in Bethesda's textures it is often a gloss
			// or specular mask, and FBX importers make any alpha in a colour texture see-through)
			String file = names.name_for(string::tformat("%s|%s", o.alpha ? "da" : "d", key), base, &fresh);
			if (fresh)
			{
				write_picture(m.images.get_ref((sz)p.image), dir, file, o.alpha)!;
				names.written++;
			}
			o.diffuse = string::tformat("textures/%s", file);
		}
		if (p.normal_map > 0 && p.normal_map <= m.images.len())
		{
			String file = names.name_for(string::tformat("n|%s", key), string::tformat("%s_n", base), &fresh);
			if (fresh)
			{
				write_picture(m.images.get_ref((sz)p.normal_map - 1), dir, file)!;
				names.written++;
			}
			o.normal = string::tformat("textures/%s", file);
		}
	}
	return outs;
}

<*
 Writes `m` as `dir\name.obj` (and `name.mtl`) or `dir\name.fbx`, its
 textures into `dir\textures\`. `unit_cm`: the size of one of its units, in
 centimetres (FBX). Mesh.compute_shading is run if it was not.
*>
fn void? export_model(Mesh* m, String dir, String name, ModelFormat format, double unit_cm, ExportNames* names)
{
	if (m.nrm.len() != m.pos.len()) m.compute_shading();
	@pool()
	{
		PartOut[] outs = prepare_parts(m, dir, names)!;
		switch (format)
		{
			case OBJ: write_obj(m, outs, dir, name)!;
			case FBX: write_fbx(m, outs, dir, name, unit_cm)!;
		}
	};
}

<* The size of one unit of the model, in centimetres: metres for Starfield, 70 units a metre before. *>
fn double unit_cm_of(Mesh* m) => m.pbr ? 100.0 : 100.0 / 70.0;

// ---------------------------------------------------------------- OBJ

fn void? write_obj(Mesh* m, PartOut[] outs, String dir, String name) @private
{
	DString mtl;
	mtl.init(tmem);
	mtl.appendf("# Bethesda Archive Manager\n");
	foreach (i, &p : m.parts)
	{
		PartOut* o = &outs[i];
		mtl.appendf("\nnewmtl %s\nKa 0 0 0\nKd 1 1 1\nKs 0 0 0\nd 1\nillum 1\n", o.name);
		if (o.diffuse.len) mtl.appendf("map_Kd %s\n", o.diffuse);
		if (o.diffuse.len && o.alpha) mtl.appendf("map_d %s\n", o.diffuse);
		if (o.normal.len) mtl.appendf("map_Bump %s\n", o.normal);
	}
	file::save(string::tformat("%s\\%s.mtl", dir, name), mtl.str_view())!;

	DString s;
	s.init(tmem, m.pos.len() * 40 + m.tris.len() * 12);
	s.appendf("# Bethesda Archive Manager\nmtllib %s.mtl\n", name);
	sz nv = m.pos.len() / 3;
	bool colors = m.col.len() == nv * 4;
	for (sz v = 0; v < nv; v++)
	{
		float x = m.pos[v * 3];
		float y = m.pos[v * 3 + 1];
		float z = m.pos[v * 3 + 2];
		if (colors)
		{
			s.appendf("v %.5f %.5f %.5f %.4f %.4f %.4f\n", x, z, -y,
				m.col[v * 4] / 255.0f, m.col[v * 4 + 1] / 255.0f, m.col[v * 4 + 2] / 255.0f);
		}
		else
		{
			s.appendf("v %.5f %.5f %.5f\n", x, z, -y);
		}
	}
	bool uvs = m.uv.len() == nv * 2;
	if (uvs) for (sz v = 0; v < nv; v++) s.appendf("vt %.5f %.5f\n", m.uv[v * 2], 1.0f - m.uv[v * 2 + 1]);
	for (sz v = 0; v < nv; v++) s.appendf("vn %.4f %.4f %.4f\n", m.nrm[v * 3], m.nrm[v * 3 + 2], -m.nrm[v * 3 + 1]);
	foreach (i, &p : m.parts)
	{
		if (!p.tri_count) continue;
		s.appendf("\no %s\nusemtl %s\n", outs[i].name, outs[i].name);
		for (uint t = p.first_tri; t < p.first_tri + p.tri_count; t++)
		{
			uint a = m.tris[(sz)t * 3] + 1;
			uint b = m.tris[(sz)t * 3 + 1] + 1;
			uint c = m.tris[(sz)t * 3 + 2] + 1;
			if (uvs)
			{
				s.appendf("f %d/%d/%d %d/%d/%d %d/%d/%d\n", a, a, a, b, b, b, c, c, c);
			}
			else
			{
				s.appendf("f %d//%d %d//%d %d//%d\n", a, a, b, b, c, c);
			}
		}
	}
	file::save(string::tformat("%s\\%s.obj", dir, name), s.str_view())!;
}

// ---------------------------------------------------------------- FBX (binary, 7.4)

struct FbxNode @private
{
	sz start;         // where its record begins
	uint props;       // properties written so far
	sz props_start;   // where its property list begins
	sz props_end;     // where it ends (set at its first child or its end)
	bool children;
}

struct FbxLink @private
{
	long child;
	long parent;
	String prop;    // "": an object-object link
}

struct Fbx @private
{
	List{char} out;
	List{FbxNode} open;
	long next_id;
}

fn void Fbx.u8(&self, char v) @private => self.out.push(v);
fn void Fbx.u32(&self, uint v) @private
{
	for (int i = 0; i < 4; i++) self.out.push((char)(v >> (uint)(i * 8)));
}
fn void Fbx.u64(&self, ulong v) @private
{
	for (int i = 0; i < 8; i++) self.out.push((char)(v >> (ulong)(i * 8)));
}
fn void Fbx.patch32(&self, sz at, uint v) @private
{
	for (int i = 0; i < 4; i++) self.out[at + i] = (char)(v >> (uint)(i * 8));
}

fn void Fbx.begin(&self, String name) @private
{
	if (self.open.len())
	{
		FbxNode* parent = &self.open[^1];
		if (!parent.children)
		{
			parent.children = true;
			parent.props_end = self.out.len();
		}
	}
	FbxNode n = { .start = self.out.len() };
	self.u32(0);   // end offset
	self.u32(0);   // property count
	self.u32(0);   // property list length
	self.u8((char)name.len);
	self.out.push_all((char[])name);
	n.props_start = self.out.len();
	self.open.push(n);
}

fn void Fbx.end(&self) @private
{
	FbxNode n = self.open.pop()!!;
	if (!n.children) n.props_end = self.out.len();
	// a nested list (or no properties) ends with a null record
	if (n.children || !n.props) for (int i = 0; i < 13; i++) self.u8(0);
	self.patch32(n.start, (uint)self.out.len());
	self.patch32(n.start + 4, n.props);
	self.patch32(n.start + 8, (uint)(n.props_end - n.props_start));
}

fn void Fbx.prop(&self) @private => self.open[^1].props++;

fn void Fbx.i(&self, int v) @private { self.prop(); self.u8('I'); self.u32((uint)v); }
fn void Fbx.l(&self, long v) @private { self.prop(); self.u8('L'); self.u64((ulong)v); }
fn void Fbx.d(&self, double v) @private { self.prop(); self.u8('D'); self.u64(bitcast(v, ulong)); }
fn void Fbx.c(&self, bool v) @private { self.prop(); self.u8('C'); self.u8(v ? 1 : 0); }
fn void Fbx.s(&self, String v) @private
{
	self.prop();
	self.u8('S');
	self.u32((uint)v.len);
	self.out.push_all((char[])v);
}
fn void Fbx.raw(&self, char[] v) @private
{
	self.prop();
	self.u8('R');
	self.u32((uint)v.len);
	self.out.push_all(v);
}
fn void Fbx.doubles(&self, double[] v) @private
{
	self.prop();
	self.u8('d');
	self.u32((uint)v.len);
	self.u32(0);
	self.u32((uint)(v.len * 8));
	foreach (x : v) self.u64(bitcast(x, ulong));
}
fn void Fbx.ints(&self, int[] v) @private
{
	self.prop();
	self.u8('i');
	self.u32((uint)v.len);
	self.u32(0);
	self.u32((uint)(v.len * 4));
	foreach (x : v) self.u32((uint)x);
}

<* A node holding one value. *>
macro void Fbx.leaf_i(&self, String name, int v) { self.begin(name); self.i(v); self.end(); }
macro void Fbx.leaf_s(&self, String name, String v) { self.begin(name); self.s(v); self.end(); }
macro void Fbx.leaf_d(&self, String name, double v) { self.begin(name); self.d(v); self.end(); }

<* A Properties70 "P" entry: name, type, label, flags; the value follows. *>
fn void Fbx.p(&self, String name, String type, String label, String flags) @private
{
	self.begin("P");
	self.s(name);
	self.s(type);
	self.s(label);
	self.s(flags);
}

fn void Fbx.p_int(&self, String name, int v) @private { self.p(name, "int", "Integer", ""); self.i(v); self.end(); }
fn void Fbx.p_double(&self, String name, double v) @private { self.p(name, "double", "Number", ""); self.d(v); self.end(); }

<* An object's name as FBX stores it: "name\x00\x01Class" (tmem). *>
fn String fbx_name(String name, String class) @private => string::tformat("%s\x00\x01%s", name, class);

fn void? write_fbx(Mesh* m, PartOut[] outs, String dir, String name, double unit_cm) @private
{
	Fbx f;
	f.out.init(tmem, m.pos.len() * 40 + m.tris.len() * 60 + 4096);
	f.open.init(tmem);
	f.next_id = 1000000;
	f.out.push_all((char[])"Kaydara FBX Binary  ");
	f.out.push_all({ 0x00, 0x1A, 0x00 });
	f.u32(7400);

	f.begin("FBXHeaderExtension");
	f.leaf_i("FBXHeaderVersion", 1003);
	f.leaf_i("FBXVersion", 7400);
	f.begin("CreationTimeStamp");
	f.leaf_i("Version", 1000);
	f.leaf_i("Year", 1970);
	f.leaf_i("Month", 1);
	f.leaf_i("Day", 1);
	f.leaf_i("Hour", 10);
	f.leaf_i("Minute", 0);
	f.leaf_i("Second", 0);
	f.leaf_i("Millisecond", 0);
	f.end();
	f.leaf_s("Creator", "Bethesda Archive Manager");
	f.end();
	// the file id and creation time that go with the footer below (as Blender writes them)
	f.begin("FileId");
	f.raw({ 0x28, 0xb3, 0x2a, 0xeb, 0xb6, 0x24, 0xcc, 0xc2, 0xbf, 0xc8, 0xb0, 0x2a, 0xa9, 0x2b, 0xfc, 0xf1 });
	f.end();
	f.leaf_s("CreationTime", "1970-01-01 10:00:00:000");
	f.leaf_s("Creator", "Bethesda Archive Manager");

	f.begin("GlobalSettings");
	f.leaf_i("Version", 1000);
	f.begin("Properties70");
	f.p_int("UpAxis", 2);
	f.p_int("UpAxisSign", 1);
	f.p_int("FrontAxis", 1);
	f.p_int("FrontAxisSign", -1);
	f.p_int("CoordAxis", 0);
	f.p_int("CoordAxisSign", 1);
	f.p_int("OriginalUpAxis", 2);
	f.p_int("OriginalUpAxisSign", 1);
	f.p_double("UnitScaleFactor", unit_cm);
	f.p_double("OriginalUnitScaleFactor", unit_cm);
	f.end();
	f.end();

	f.begin("Documents");
	f.leaf_i("Count", 1);
	f.begin("Document");
	f.l(f.next_id++);
	f.s("");
	f.s("Scene");
	f.begin("Properties70");
	f.p("SourceObject", "object", "", "");
	f.end();
	f.p("ActiveAnimStackName", "KString", "", "");
	f.s("");
	f.end();
	f.end();
	f.begin("RootNode");
	f.l(0);
	f.end();
	f.end();
	f.end();

	f.begin("References");
	f.end();

	// what each part is written as
	uint parts;
	uint textures;
	foreach (i, &p : m.parts)
	{
		if (!p.tri_count) continue;
		parts++;
		if (outs[i].diffuse.len) textures++;
		if (outs[i].normal.len) textures++;
	}
	f.begin("Definitions");
	f.leaf_i("Version", 100);
	f.leaf_i("Count", (int)(1 + parts * 3 + textures * 2));
	String[*] types = { "GlobalSettings", "Model", "Geometry", "Material", "Texture", "Video" };
	uint[*] counts = { 1, parts, parts, parts, textures, textures };
	foreach (k, t : types)
	{
		if (!counts[k]) continue;
		f.begin("ObjectType");
		f.s(t);
		f.leaf_i("Count", (int)counts[k]);
		f.end();
	}
	f.end();

	// connections, written after the objects: child, parent, and the property for "OP"
	List{FbxLink} links;
	links.init(tmem);

	sz nv = m.pos.len() / 3;
	bool uvs = m.uv.len() == nv * 2;
	bool colors = m.col.len() == nv * 4;
	f.begin("Objects");
	foreach (i, &p : m.parts)
	{
		if (!p.tri_count) continue;
		PartOut* o = &outs[i];
		// the vertices this part uses, numbered from 0
		List{uint} verts;
		verts.init(tmem);
		int[] local = mem::talloc_array(int, nv);
		local[..] = -1;
		sz corners = (sz)p.tri_count * 3;
		int[] index = mem::talloc_array(int, corners);
		int[] corner_vertex = mem::talloc_array(int, corners);
		for (sz k = 0; k < corners; k++)
		{
			uint v = m.tris[(sz)p.first_tri * 3 + k];
			if (local[v] < 0)
			{
				local[v] = (int)verts.len();
				verts.push(v);
			}
			corner_vertex[k] = local[v];
			index[k] = k % 3 == 2 ? ~local[v] : local[v];
		}
		double[] positions = mem::talloc_array(double, verts.len() * 3);
		foreach (k, v : verts) for (int a = 0; a < 3; a++) positions[k * 3 + a] = m.pos[(sz)v * 3 + a];
		double[] normals = mem::talloc_array(double, corners * 3);
		for (sz k = 0; k < corners; k++)
		{
			uint v = verts[corner_vertex[k]];
			for (int a = 0; a < 3; a++) normals[k * 3 + a] = m.nrm[(sz)v * 3 + a];
		}

		long geometry = f.next_id++;
		f.begin("Geometry");
		f.l(geometry);
		f.s(fbx_name(o.name, "Geometry"));
		f.s("Mesh");
		f.begin("Properties70");
		f.end();
		f.leaf_i("GeometryVersion", 124);
		f.begin("Vertices");
		f.doubles(positions);
		f.end();
		f.begin("PolygonVertexIndex");
		f.ints(index);
		f.end();

		f.begin("LayerElementNormal");
		f.i(0);
		f.leaf_i("Version", 102);
		f.leaf_s("Name", "");
		f.leaf_s("MappingInformationType", "ByPolygonVertex");
		f.leaf_s("ReferenceInformationType", "Direct");
		f.begin("Normals");
		f.doubles(normals);
		f.end();
		f.end();
		if (colors)
		{
			double[] col = mem::talloc_array(double, verts.len() * 4);
			foreach (k, v : verts) for (int a = 0; a < 4; a++) col[k * 4 + a] = m.col[(sz)v * 4 + a] / 255.0;
			f.begin("LayerElementColor");
			f.i(0);
			f.leaf_i("Version", 101);
			f.leaf_s("Name", "Col");
			f.leaf_s("MappingInformationType", "ByPolygonVertex");
			f.leaf_s("ReferenceInformationType", "IndexToDirect");
			f.begin("Colors");
			f.doubles(col);
			f.end();
			f.begin("ColorIndex");
			f.ints(corner_vertex);
			f.end();
			f.end();
		}
		if (uvs)
		{
			double[] uv = mem::talloc_array(double, verts.len() * 2);
			foreach (k, v : verts)
			{
				uv[k * 2] = m.uv[(sz)v * 2];
				uv[k * 2 + 1] = 1.0 - m.uv[(sz)v * 2 + 1];
			}
			f.begin("LayerElementUV");
			f.i(0);
			f.leaf_i("Version", 101);
			f.leaf_s("Name", "UVMap");
			f.leaf_s("MappingInformationType", "ByPolygonVertex");
			f.leaf_s("ReferenceInformationType", "IndexToDirect");
			f.begin("UV");
			f.doubles(uv);
			f.end();
			f.begin("UVIndex");
			f.ints(corner_vertex);
			f.end();
			f.end();
		}
		f.begin("LayerElementMaterial");
		f.i(0);
		f.leaf_i("Version", 101);
		f.leaf_s("Name", "");
		f.leaf_s("MappingInformationType", "AllSame");
		f.leaf_s("ReferenceInformationType", "IndexToDirect");
		f.begin("Materials");
		f.ints({ 0 });
		f.end();
		f.end();
		f.begin("Layer");
		f.i(0);
		f.leaf_i("Version", 100);
		String[4] elements = { "LayerElementNormal", colors ? "LayerElementColor" : "", uvs ? "LayerElementUV" : "", "LayerElementMaterial" };
		foreach (e : elements)
		{
			if (!e.len) continue;
			f.begin("LayerElement");
			f.leaf_s("Type", e);
			f.leaf_i("TypedIndex", 0);
			f.end();
		}
		f.end();
		f.end();

		long model = f.next_id++;
		f.begin("Model");
		f.l(model);
		f.s(fbx_name(o.name, "Model"));
		f.s("Mesh");
		f.leaf_i("Version", 232);
		f.begin("Properties70");
		f.end();
		f.begin("Shading");
		f.c(true);
		f.end();
		f.leaf_s("Culling", "CullingOff");
		f.end();

		long material = f.next_id++;
		f.begin("Material");
		f.l(material);
		f.s(fbx_name(o.name, "Material"));
		f.s("");
		f.leaf_i("Version", 102);
		f.leaf_s("ShadingModel", "Phong");
		f.leaf_i("MultiLayer", 0);
		f.begin("Properties70");
		f.p("DiffuseColor", "Color", "", "A");
		f.d(1);
		f.d(1);
		f.d(1);
		f.end();
		f.p_double("DiffuseFactor", 1);
		f.p("SpecularColor", "Color", "", "A");
		f.d(0);
		f.d(0);
		f.d(0);
		f.end();
		f.end();
		f.end();

		links.push({ model, 0, "" });
		links.push({ geometry, model, "" });
		links.push({ material, model, "" });

		String[2] maps = { o.diffuse, o.normal };
		foreach (k, rel : maps)
		{
			if (!rel.len) continue;
			String file_name = base_name(rel);
			String abs = string::tformat("%s\\%s", dir, rel);
			String rel_win = string::tformat("textures\\%s.png", file_name);
			long video = f.next_id++;
			f.begin("Video");
			f.l(video);
			f.s(fbx_name(file_name, "Video"));
			f.s("Clip");
			f.leaf_s("Type", "Clip");
			f.begin("Properties70");
			f.p("Path", "KString", "XRefUrl", "");
			f.s(abs);
			f.end();
			f.end();
			f.leaf_i("UseMipMap", 0);
			f.leaf_s("Filename", abs);
			f.leaf_s("RelativeFilename", rel_win);
			f.end();

			long texture = f.next_id++;
			f.begin("Texture");
			f.l(texture);
			f.s(fbx_name(file_name, "Texture"));
			f.s("");
			f.leaf_s("Type", "TextureVideoClip");
			f.leaf_i("Version", 202);
			f.leaf_s("TextureName", fbx_name(file_name, "Texture"));
			f.begin("Properties70");
			f.p("UseMaterial", "bool", "", "");
			f.i(1);
			f.end();
			f.end();
			f.leaf_s("Media", fbx_name(file_name, "Video"));
			f.leaf_s("FileName", abs);
			f.leaf_s("RelativeFilename", rel_win);
			f.begin("ModelUVTranslation");
			f.d(0);
			f.d(0);
			f.end();
			f.begin("ModelUVScaling");
			f.d(1);
			f.d(1);
			f.end();
			f.leaf_s("Texture_Alpha_Source", k == 0 && o.alpha ? "Alpha_Black" : "None");
			f.begin("Cropping");
			f.i(0);
			f.i(0);
			f.i(0);
			f.i(0);
			f.end();
			f.end();

			links.push({ video, texture, "" });
			if (k == 0)
			{
				links.push({ texture, material, "DiffuseColor" });
				if (o.alpha) links.push({ texture, material, "TransparentColor" });
			}
			else
			{
				links.push({ texture, material, "NormalMap" });
			}
		}
	}
	f.end();

	f.begin("Connections");
	foreach (k : links)
	{
		f.begin("C");
		f.s(k.prop.len ? "OP" : "OO");
		f.l(k.child);
		f.l(k.parent);
		if (k.prop.len) f.s(k.prop);
		f.end();
	}
	f.end();

	// the end of the top-level list, then the footer
	for (int i = 0; i < 13; i++) f.u8(0);
	f.out.push_all({ 0xfa, 0xbc, 0xab, 0x09, 0xd0, 0xc8, 0xd4, 0x66, 0xb1, 0x76, 0xfb, 0x83, 0x1c, 0xf7, 0x26, 0x7e });
	f.u32(0);
	sz at = f.out.len();
	sz pad = ((at + 15) & ~(sz)15) - at;
	if (!pad) pad = 16;
	for (sz i = 0; i < pad; i++) f.u8(0);
	f.u32(7400);
	for (int i = 0; i < 120; i++) f.u8(0);
	f.out.push_all({ 0xf8, 0x5a, 0x8c, 0x6a, 0xde, 0xf5, 0xd9, 0x7e, 0xec, 0xe9, 0x0c, 0xe3, 0x75, 0x8f, 0x29, 0x0b });
	file::save(string::tformat("%s\\%s.fbx", dir, name), f.out.array_view())!;
}

faultdef NO_GEOMETRY;

<*
 Reads the .nif `nif` and writes it as `out_dir\name.<format>` with its
 textures, found from `data_dir` (its Data folder; "" unknown) and `own`
 (the archive it came from; may be null) the way the preview finds them,
 decoded at full size. Returns how many textures the model got.
*>
fn uint? export_file(char[] nif, String name, String data_dir, Archive* own, String out_dir, ModelFormat format, ExportNames* names)
{
	GeometrySource src = { data_dir, own };
	Mesh mesh = load(nif, mem, &read_geometry, &src)!;
	defer mesh.free();
	if (!mesh.triangle_count()) return NO_GEOMETRY~;
	uint found = load_textures(&mesh, data_dir, own, uint::max);
	load_maps(&mesh, data_dir, own, uint::max);
	if (!file::is_dir(out_dir)) path::mkdir(out_dir, true)!;
	export_model(&mesh, out_dir, name, format, unit_cm_of(&mesh), names)!;
	return found;
}

<* A model's file name without its folder and ".nif", as an export is named (tmem). *>
fn String export_name(String path) => base_name(path);
