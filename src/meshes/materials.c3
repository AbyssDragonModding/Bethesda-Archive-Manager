<*
 Starfield materials: which textures a ".mat" material uses.

 A Starfield model names its material by path ("Materials\SetDressing\X.mat").
 The game's own materials are not files: they are compiled into component
 databases (materials\materialsbeta.cdb in "Starfield - Materials.ba2", and
 one under materials\creations\<name>\ for each DLC and creation). A mod
 may ship real .mat files instead: JSON, with the same objects.

 Both hold objects with components. A material's chain to its colour texture:
   material ─LayerID 0→ layer ─MaterialID→ material ─TextureSetID→ texture set
   ─MRTextureFile 0→ "Data\Textures\...\x_color.dds"
 (more layers: LayerID 1, 2, …; a texture set's other files: MRTextureFile 1,
 2, … normal, opacity, roughness …). An object without a component inherits
 it from its parent object (a template such as "1LayerStandard").

 The database (.cdb) is a chunked, self-describing format:
   "BETH" header, "STRT" the string table, "TYPE" + "CLAS" the class
   definitions, then the data: "OBJT" (a whole object) / "DIFF" (the fields
   that differ from the parent), each followed by "LIST" / "MAPC" / "USER"
   chunks for the lists, maps and special values in it.
 The first data object of interest is BSComponentDB2::DBFileIndex: its
 Objects list (a resource ID — CRC32 of the folder and of the file name — the
 object's DBID and its parent) and its Components list (object, index, type).
 Every OBJT / DIFF chunk after that is the data of the next component, in
 the order of that list. Only the four component types above are decoded.
*>
module bam::meshes;
import std::io, std::math, std::collections::list, std::collections::map, std::encoding::json, std::collections::object;
import bam::formats::bin;

faultdef BAD_MATERIAL_DB, MATERIAL_NOT_FOUND;

// ---------------------------------------------------------------- Bethesda's CRC32 (resource IDs)

uint[256] crc_table @private;

fn void init_crc_table() @init @private
{
	for (uint i = 0; i < 256; i++)
	{
		uint c = i;
		for (int k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
		crc_table[i] = c;
	}
}

<* CRC32 as Bethesda's resource IDs use it: no inversion before or after. *>
fn uint bethesda_crc(String s)
{
	uint c = 0;
	foreach (ch : s) c = crc_table[(c ^ ch) & 0xFF] ^ (c >> 8);
	return c;
}

<*
 "Materials/X/Y.MAT", "data\materials\x\y.mat" → "materials\x\y.mat" (tmem):
 the path in an archive.
*>
fn String normalize_material_path(String path)
{
	String p = path.to_lower_tcopy();
	char[] c = (char[])p;
	foreach (&ch : c) if (*ch == '/') *ch = '\\';
	// Fallout 76 writes where the file was made: "c:\projects\fallout4\build\pc\data\materials\…"
	if (try at = p.index_of("\\materials\\")) p = p[at + 1..];
	while (p.len && p[0] == '\\') p = p[1..];
	if (p.starts_with("data\\")) p = p[5..];
	if (!p.starts_with("materials\\")) p = string::tformat("materials\\%s", p);
	return p;
}

<* The resource ID of a material path: CRC of the file name (without extension) << 32 | CRC of its folder. *>
fn ulong material_key(String path)
{
	String p = normalize_material_path(path);
	sz slash = p.rindex_of_char('\\') ?? 0;
	String dir = p[:slash];
	String name = p[slash + 1..];
	sz dot = name.rindex_of_char('.') ?? name.len;
	return (ulong)bethesda_crc(name[:dot]) << 32 | bethesda_crc(dir);
}

// ---------------------------------------------------------------- the database

enum LinkKind : char
{
	LAYER,
	MATERIAL,
	TEXTURE_SET,
}

const int MAX_INHERIT = 32;
const uint MAX_LAYERS = 6;
const uint MAX_TEXTURE_SLOTS = 24;

<* What a component database says about materials' textures. *>
struct MaterialDb
{
	Allocator allocator;
	HashMap{ulong, uint} mats;        // material_key → DBID
	uint[] parent;                    // DBID → parent DBID (0: none)
	HashMap{ulong, uint} links;       // link_key → DBID
	HashMap{ulong, String} textures;  // texture_key → file name (as the database gives it)
	HashMap{ulong, Replacement} replacements;   // texture_key → the flat colour used instead of the texture
	HashMap{uint, bool} vertex_tint;  // material object → BSMaterial::ParamBool 0: its vertex colours are its tint
	HashMap{uint, bool} tint_lerp;    // material object → its MaterialOverrideColorTypeComponent is "Lerp" (else "Multiply")
	HashMap{ulong, LookValues} looks; // look_key → what an alpha, decal, effect or shader route component gives
	DynamicArenaAllocator names;
	bool all_slots;                   // every MRTextureFile, not only the colour (slot 0)
}

fn ulong link_key(uint dbid, LinkKind kind, uint index) @private => (ulong)dbid << 24 | (ulong)kind.ordinal << 16 | index;
fn ulong texture_key(uint dbid, uint index) @private => (ulong)dbid << 16 | index;
fn ulong look_key(uint dbid, LookKind kind) @private => (ulong)dbid << 8 | kind.ordinal;

fn void MaterialDb.free(&self)
{
	if (!self.allocator) return;
	self.mats.free();
	if (self.parent.len) alloc::free(self.allocator, self.parent.ptr);
	self.links.free();
	self.textures.free();
	self.replacements.free();
	self.vertex_tint.free();
	self.tint_lerp.free();
	self.looks.free();
	self.names.free();
	*self = {};
}

const String DB_INDEX_TYPE @private = "BSComponentDB2::DBFileIndex";
const String DB_OBJECTS_TYPE @private = "BSComponentDB2::DBFileIndex::ObjectInfo";
const String DB_COMPONENTS_TYPE @private = "BSComponentDB2::DBFileIndex::ComponentInfo";
const uint EXT_MAT @private = 0x0074616D;   // "mat\0"

<* A chunk of the database: its tag and contents. *>
struct DbChunk @private
{
	char[4] tag;
	char[] data;
}

fn DbChunk? next_chunk(bin::Reader* r) @private
{
	char[] tag = r.bytes(4)!;
	uint size = r.u32()!;
	DbChunk c = { .data = r.bytes(size)! };
	c.tag[..] = tag[..];
	return c;
}

fn bool DbChunk.is(&self, String tag) => (String)self.tag[..] == tag;

<* Offset of `s` in the string table, or uint::max. *>
fn uint string_offset(char[] table, String s) @private
{
	sz i = 0;
	while (i < table.len)
	{
		sz end = i;
		while (end < table.len && table[end]) end++;
		if ((String)table[i:end - i] == s) return (uint)i;
		i = end + 1;
	}
	return uint::max;
}

<*
 Reads a .cdb file. `all_slots`: keep every texture of the texture sets
 (extraction), not only the colour texture (the preview).
*>
fn MaterialDb? load_material_db(char[] data, Allocator allocator, bool all_slots = false)
{
	MaterialDb db = { .allocator = allocator, .all_slots = all_slots };
	db.mats.init(allocator);
	db.links.init(allocator);
	db.textures.init(allocator);
	db.replacements.init(allocator);
	db.vertex_tint.init(allocator);
	db.tint_lerp.init(allocator);
	db.looks.init(allocator);
	db.names.init(allocator, 256 * 1024);
	if (catch err = read_material_db(&db, data))
	{
		db.free();
		return err~;
	}
	return db;
}

fn void? read_material_db(MaterialDb* db, char[] data) @private
{
	bin::Reader r = bin::reader(data);
	DbChunk beth = next_chunk(&r)!;
	if (!beth.is("BETH")) return BAD_MATERIAL_DB~;
	DbChunk strt = next_chunk(&r)!;
	if (!strt.is("STRT")) return BAD_MATERIAL_DB~;
	char[] table = strt.data;
	uint t_index = string_offset(table, DB_INDEX_TYPE);
	uint t_objects = string_offset(table, DB_OBJECTS_TYPE);
	uint t_components = string_offset(table, DB_COMPONENTS_TYPE);
	uint[3] t_link = {
		string_offset(table, "BSMaterial::LayerID"),
		string_offset(table, "BSMaterial::MaterialID"),
		string_offset(table, "BSMaterial::TextureSetID"),
	};
	uint t_texture = string_offset(table, "BSMaterial::MRTextureFile");
	uint t_replacement = string_offset(table, "BSMaterial::TextureReplacement");
	uint t_param_bool = string_offset(table, "BSMaterial::ParamBool");
	uint t_color_mode = string_offset(table, "BSMaterial::MaterialOverrideColorTypeComponent");
	uint[LookKind::len] t_look;
	foreach (i, kind : LookKind::values) t_look[i] = string_offset(table, kind.type);
	if (t_index == uint::max) return BAD_MATERIAL_DB~;

	// up to the index: the class definitions and whatever comes first
	bool found_index;
	while (r.remaining() > 0)
	{
		DbChunk c = next_chunk(&r)!;
		if (c.is("OBJT") && c.data.len >= 4 && bin::read_u32_at(c.data, 0) == t_index)
		{
			found_index = true;
			break;
		}
	}
	if (!found_index) return BAD_MATERIAL_DB~;

	// its lists, then the components' data
	char[] objects;
	char[] components;
	sz component = 0;
	sz component_count = 0;
	@pool()
	{
		uint[] comp_object;
		ushort[] comp_index;
		while (r.remaining() > 0)
		{
			DbChunk c = next_chunk(&r)!;
			if (c.data.len < 4) continue;
			uint type = bin::read_u32_at(c.data, 0);
			if (c.is("LIST"))
			{
				if (type == t_objects && !objects.len) objects = c.data;
				if (type == t_components && !components.len)
				{
					components = c.data;
					read_objects(db, objects)!;
					if (components.len < 8) return BAD_MATERIAL_DB~;
					component_count = bin::read_u32_at(components, 4);
					if (component_count > (components.len - 8) / 8) return BAD_MATERIAL_DB~;
					comp_object = alloc::new_array(tmem, uint, component_count);
					comp_index = alloc::new_array(tmem, ushort, component_count);
					for (sz i = 0; i < component_count; i++)
					{
						comp_object[i] = bin::read_u32_at(components, 8 + i * 8);
						comp_index[i] = (ushort)components[12 + i * 8] | (ushort)components[13 + i * 8] << 8;
					}
				}
				continue;
			}
			if (!c.is("OBJT") && !c.is("DIFF")) continue;
			if (!components.len) return BAD_MATERIAL_DB~;
			if (component >= component_count) break;
			sz k = component++;
			bool diff = c.is("DIFF");
			bin::Reader v = bin::reader(c.data[4..]);
			uint object = comp_object[k];
			uint index = comp_index[k];
			if (type == t_replacement)
			{
				if (index != 0 && !db.all_slots) continue;
				Replacement? rep = component_replacement(&v, diff);
				if (try rep) db.replacements.set(texture_key(object, index), rep);
				continue;
			}
			if (type == t_param_bool && t_param_bool != uint::max)
			{
				// on a layer's material object, ParamBool 0 is "use the vertex colours as the tint"
				if (index != 0) continue;
				if (diff)
				{
					ushort? f = v.u16();
					if (catch f) continue;
					if (f != 0) continue;
				}
				char? b = v.u8();
				if (try b) db.vertex_tint.set(object, b != 0);
				continue;
			}
			if (type == t_color_mode && t_color_mode != uint::max)
			{
				String? mode = component_string(&v, diff);
				if (try mode) db.tint_lerp.set(object, mode == "Lerp");
				continue;
			}
			bool looked;
			foreach (i, t : t_look)
			{
				if (t != type || t == uint::max) continue;
				LookKind kind = LookKind::values[i];
				LookValues vals;
				(void)read_look(&v, diff, kind.schema, 0, kind, &vals);
				if (vals.known) db.looks.set(look_key(object, kind), vals);
				looked = true;
				break;
			}
			if (looked) continue;
			if (type == t_texture)
			{
				if (index != 0 && !db.all_slots) continue;
				String? name = component_string(&v, diff);
				if (catch name) continue;
				if (!name.len) continue;
				db.textures.set(texture_key(object, index), name.copy(&db.names));
				continue;
			}
			foreach (kind, t : t_link)
			{
				if (t != type || t == uint::max) continue;
				uint? target = component_id(&v, diff);
				if (catch target) break;
				db.links.set(link_key(object, (LinkKind)kind, index), target);
				break;
			}
		}
	};
	if (!components.len) return BAD_MATERIAL_DB~;
}

<* The objects list: every object's parent, and the DBID of every material file. *>
fn void? read_objects(MaterialDb* db, char[] list) @private
{
	if (list.len < 8) return BAD_MATERIAL_DB~;
	uint count = bin::read_u32_at(list, 4);
	if (!count) return;
	sz stride = (list.len - 8) / count;
	if (stride < 20) return BAD_MATERIAL_DB~;    // resource ID (12), DBID, parent
	uint max_id = 0;
	for (uint i = 0; i < count; i++) max_id = math::max(max_id, bin::read_u32_at(list, 8 + i * stride + 12));
	if (max_id > 64 * 1024 * 1024) return BAD_MATERIAL_DB~;
	db.parent = alloc::new_array(db.allocator, uint, (sz)max_id + 1);
	for (uint i = 0; i < count; i++)
	{
		sz o = 8 + (sz)i * stride;
		uint file = bin::read_u32_at(list, o);
		uint ext = bin::read_u32_at(list, o + 4);
		uint dir = bin::read_u32_at(list, o + 8);
		uint id = bin::read_u32_at(list, o + 12);
		uint parent = bin::read_u32_at(list, o + 16);
		db.parent[id] = parent;
		if (ext == EXT_MAT) db.mats.set((ulong)file << 32 | dir, id);
	}
}

<*
 A texture slot's flat colour (BSMaterial::TextureReplacement): used when
 the slot has no texture and the replacement is enabled. A DIFF gives only
 some of the values: the others come from the parent's.
*>
struct Replacement
{
	char known;          // bit 0: enabled given; bits 1..4: the channels given
	bool enabled;
	float[4] rgba;
}

<* OBJT: bool, float × 4. DIFF: field 0 the bool; field 1 Color → field 0 Value → fields 0..3. *>
fn Replacement? component_replacement(bin::Reader* v, bool diff) @private
{
	Replacement rep;
	if (!diff)
	{
		rep.enabled = v.u8()! != 0;
		for (int i = 0; i < 4; i++) rep.rgba[i] = bitcast(v.u32()!, float);
		rep.known = 0x1F;
		return rep;
	}
	while (true)
	{
		ushort f = v.u16()!;
		if (f == 0xFFFF) break;
		if (f == 0)
		{
			rep.enabled = v.u8()! != 0;
			rep.known |= 1;
			continue;
		}
		if (f != 1) return BAD_MATERIAL_DB~;
		while (true)                                  // Color
		{
			ushort g = v.u16()!;
			if (g == 0xFFFF) break;
			if (g != 0) return BAD_MATERIAL_DB~;
			while (true)                              // Value: x, y, z, w
			{
				ushort h = v.u16()!;
				if (h == 0xFFFF) break;
				if (h > 3) return BAD_MATERIAL_DB~;
				rep.rgba[h] = bitcast(v.u32()!, float);
				rep.known |= (char)(2 << h);
			}
		}
	}
	return rep;
}

<* A BSComponentDB2::ID component: OBJT the value; DIFF field 0 → field 0 → the value. *>
fn uint? component_id(bin::Reader* v, bool diff) @private
{
	if (diff)
	{
		if (v.u16()! != 0) return MATERIAL_NOT_FOUND~;
		if (v.u16()! != 0) return MATERIAL_NOT_FOUND~;
	}
	return v.u32()!;
}

<* An MRTextureFile component: its FileName (field 0), without the closing 0. *>
fn String? component_string(bin::Reader* v, bool diff) @private
{
	if (diff && v.u16()! != 0) return MATERIAL_NOT_FOUND~;
	uint len = v.u16()!;
	String s = (String)v.bytes(len)!;
	while (s.len && s[^1] == 0) s = s[:s.len - 1];
	return s;
}

<* Follows a link of `dbid`, or of the first of its parents that has one. *>
fn uint? MaterialDb.link(&self, uint dbid, LinkKind kind, uint index)
{
	for (int depth = 0; dbid && depth < MAX_INHERIT; depth++)
	{
		if (try target = self.links.get(link_key(dbid, kind, index))) return target;
		if (dbid >= self.parent.len) break;
		dbid = self.parent[dbid];
	}
	return MATERIAL_NOT_FOUND~;
}

fn String? MaterialDb.texture(&self, uint set, uint slot)
{
	for (int depth = 0; set && depth < MAX_INHERIT; depth++)
	{
		if (try name = self.textures.get(texture_key(set, slot))) return name;
		if (set >= self.parent.len) break;
		set = self.parent[set];
	}
	return MATERIAL_NOT_FOUND~;
}

fn bool MaterialDb.has(&self, String material) => self.mats.has_key(material_key(material));

fn uint? MaterialDb.texture_set(&self, uint material, uint layer)
{
	uint l = self.link(material, LAYER, layer)!;
	uint m = self.link(l, MATERIAL, 0)!;
	return self.link(m, TEXTURE_SET, 0)!;
}

<* The colour texture of `material` (a .mat path), as the database names it ("Data\Textures\…"). *>
fn String? MaterialDb.color_texture(&self, String material) => self.slot_texture(material, 0);

<*
 The texture in `slot` of `material`'s first layer (slots other than the
 colour need all_slots): 0 colour, 1 normal, 2 opacity, 3 roughness,
 4 metalness, 5 ambient occlusion.
*>
fn String? MaterialDb.slot_texture(&self, String material, uint slot)
{
	uint id = self.mats.get(material_key(material))!;
	return self.texture(self.texture_set(id, 0)!, slot);
}

<*
 The flat colour of `material`'s first layer when it has no colour texture
 (RGBA 0..255), or MATERIAL_NOT_FOUND.
*>
fn char[4]? MaterialDb.flat_color(&self, String material) => self.flat_slot(material, 0);

<*
 The flat value used instead of the texture in `slot` (RGBA 0..255; slots
 other than the colour need all_slots), or MATERIAL_NOT_FOUND.
*>
fn char[4]? MaterialDb.flat_slot(&self, String material, uint slot)
{
	uint id = self.mats.get(material_key(material))!;
	uint set = self.texture_set(id, 0)!;
	Replacement merged;
	for (int depth = 0; set && depth < MAX_INHERIT; depth++)
	{
		if (try r = self.replacements.get(texture_key(set, slot)))
		{
			if (!(merged.known & 1) && r.known & 1)
			{
				merged.enabled = r.enabled;
				merged.known |= 1;
			}
			for (int i = 0; i < 4; i++)
			{
				char bit = (char)(2 << i);
				if (!(merged.known & bit) && r.known & bit)
				{
					merged.rgba[i] = r.rgba[i];
					merged.known |= bit;
				}
			}
		}
		if (set >= self.parent.len) break;
		set = self.parent[set];
	}
	// a colour given without saying whether it's used (a template decides): it is
	bool enabled = merged.known & 1 ? merged.enabled : (merged.known & 0x1E) != 0;
	if (!enabled) return MATERIAL_NOT_FOUND~;
	char[4] out;
	for (int i = 0; i < 4; i++)
	{
		float c = merged.known & (char)(2 << i) ? merged.rgba[i] : 1.0f;
		out[i] = (char)math::clamp(c * 255.0f + 0.5f, 0.0f, 255.0f);
	}
	return out;
}

<* How a material's first layer uses the vertex colours (Starfield). *>
enum VertexTintMode : char
{
	NONE,        // not at all (the layer's own colour tints it)
	MULTIPLY,    // texture × vertex colour
	LERP,        // the texture mixed towards the vertex colour by its alpha
}

<*
 Whether `material`'s first layer is tinted by the vertex colours (its
 material object's ParamBool 0), and how (its colour type, "Lerp" unless
 it says "Multiply"); both inherited from the parent objects.
*>
fn VertexTintMode? MaterialDb.vertex_tint_mode(&self, String material)
{
	uint id = self.mats.get(material_key(material))!;
	uint m = self.link(self.link(id, LAYER, 0)!, MATERIAL, 0)!;
	bool use;
	bool lerp = true;
	bool use_known;
	bool lerp_known;
	for (int depth = 0; m && depth < MAX_INHERIT; depth++)
	{
		if (!use_known)
		{
			if (try b = self.vertex_tint.get(m))
			{
				use = b;
				use_known = true;
			}
		}
		if (!lerp_known)
		{
			if (try b = self.tint_lerp.get(m))
			{
				lerp = b;
				lerp_known = true;
			}
		}
		if (m >= self.parent.len) break;
		m = self.parent[m];
	}
	if (!use) return NONE;
	return lerp ? VertexTintMode.LERP : VertexTintMode.MULTIPLY;
}

// ---------------------------------------------------------------- how a Starfield material is seen through

<*
 The components of a material object that say how it is seen through, and
 their fields, as the database stores them: b a bool, c a byte, f a float,
 u a u32, s a string (an enum's name), [ … ] a structure. An OBJT gives
 every field in turn; a DIFF gives (field number, value) pairs ending with
 0xFFFF, and only the fields that differ from the parent's.
*>
enum LookKind : char (String type, String schema)
{
	ALPHA { "BSMaterial::AlphaSettingsComponent", "bfs[sbbs[[u]]ffff]b" },
	DECAL { "BSMaterial::DecalSettingsComponent", "bfubb[b[s]fbcsb]sb" },
	EFFECT { "BSMaterial::EffectSettingsComponent", "bbffffbbfbbfbbbbbbfffbbsbfff" },
	ROUTE { "BSMaterial::ShaderRouteComponent", "s" },
	EMISSIVE { "BSMaterial::EmissiveSettingsComponent", "b[s[[ffff]]sfbffbff]" },
}

<* The fields kept of a LookKind component (see look_slot): u8, float bits or a LOOK_NAMES index each. *>
struct LookValues
{
	ushort known;     // bit n: value[n] given
	uint[6] value;
}

<* The enum names the kept fields can have; others read as 0xFF. *>
const String[*] LOOK_NAMES @private = {
	"Red", "Green", "Blue", "Alpha",
	"None", "Additive", "AlphaBlend", "SourceSoftAdditive", "Multiply",
	"DestinationSoftAdditive", "DestinationInvertedSoftAdditive", "TakeSmaller",
	"Deferred", "Effect",
	"MATERIAL_LAYER_0",
};

fn uint look_name(String s) @private
{
	foreach (i, n : LOOK_NAMES) if (n == s) return (uint)i;
	return 0xFF;
}

<*
 Where a field of a component is kept in LookValues (-1: not kept). `path`:
 field number + 1, and within a structure, the structure's path × 32 + its
 field number + 1.
   ALPHA: 0 HasOpacity, 1 AlphaTestThreshold, 2 Blender.UseVertexColor, 3 Blender.VertexColorChannel
   DECAL: 0 IsDecal, 1 MaterialOverallAlpha, 2 BlendMode
   EFFECT: 0 VertexColorBlend, 1 IsAlphaTested, 2 EmissiveOnlyEffect, 3 EmissiveOnlyAutomaticallyApplied,
           4 MaterialOverallAlpha, 5 BlendingMode
   ROUTE: 0 Route
   EMISSIVE: 0 Enabled, 1–4 Settings.EmissiveTint (R, G, B, A), 5 Settings.EmissiveSourceLayer
*>
fn int look_slot(LookKind kind, uint path) @private
{
	switch (kind)
	{
		case ALPHA:
			switch (path)
			{
				case 1: return 0;
				case 2: return 1;
				case 4 * 32 + 3: return 2;
				case 4 * 32 + 4: return 3;
			}
		case DECAL:
			switch (path)
			{
				case 1: return 0;
				case 2: return 1;
				case 7: return 2;
			}
		case EFFECT:
			switch (path)
			{
				case 7: return 0;
				case 8: return 1;
				case 13: return 2;
				case 14: return 3;
				case 21: return 4;
				case 24: return 5;
			}
		case ROUTE:
			if (path == 1) return 0;
		case EMISSIVE:
			// Settings (2): its EmissiveSourceLayer (1), EmissiveTint (2): a Color whose Value (1) is an XMFLOAT4
			if (path == 1) return 0;
			if (path == 2 * 32 + 1) return 5;
			uint tint = ((2 * 32 + 2) * 32 + 1) * 32;
			if (path > tint && path <= tint + 4) return (int)(path - tint);
	}
	return -1;
}

<* Where the schema item starting at `i` ends (a structure: after its "]"). *>
fn sz schema_item_end(String schema, sz i) @private
{
	if (schema[i] != '[') return i + 1;
	int depth = 0;
	for (sz j = i; j < schema.len; j++)
	{
		if (schema[j] == '[') depth++;
		if (schema[j] == ']' && --depth == 0) return j + 1;
	}
	return schema.len;
}

<* Reads a component (or a structure in it) by its schema, keeping the fields look_slot names. *>
fn void? read_look(bin::Reader* v, bool diff, String schema, uint parent, LookKind kind, LookValues* out) @private
{
	sz[32] at;
	uint count;
	for (sz i = 0; i < schema.len; i = schema_item_end(schema, i))
	{
		if (count == 32) return BAD_MATERIAL_DB~;
		at[count++] = i;
	}
	uint next;
	while (true)
	{
		uint f;
		if (diff)
		{
			ushort? g = v.u16();
			if (catch g) return;
			if (g >= count) return;    // 0xFFFF: the end
			f = g;
		}
		else
		{
			if (next >= count) return;
			f = next++;
		}
		sz s = at[f];
		uint path = parent * 32 + f + 1;
		char c = schema[s];
		if (c == '[')
		{
			sz end = schema_item_end(schema, s);
			read_look(v, diff, schema[s + 1 : end - s - 2], path, kind, out)!;
			continue;
		}
		uint value;
		switch (c)
		{
			case 'b':
			case 'c':
				value = v.u8()!;
			case 'f':
			case 'u':
				value = v.u32()!;
			case 's':
				uint len = v.u16()!;
				String str = (String)v.bytes(len)!;
				while (str.len && str[^1] == 0) str = str[:str.len - 1];
				value = look_name(str);
			default:
				return BAD_MATERIAL_DB~;
		}
		int slot = look_slot(kind, path);
		if (slot < 0) continue;
		out.value[slot] = value;
		out.known |= (ushort)(1 << slot);
	}
}

<* A component of `id` merged with its parents' (a field the object doesn't give comes from the nearest that does). *>
fn LookValues MaterialDb.merged_look(&self, uint id, LookKind kind, bool* present)
{
	LookValues merged;
	*present = false;
	for (int depth = 0; id && depth < MAX_INHERIT; depth++)
	{
		if (try l = self.looks.get(look_key(id, kind)))
		{
			*present = true;
			for (int i = 0; i < 6; i++)
			{
				ushort bit = (ushort)(1 << i);
				if (merged.known & bit || !(l.known & bit)) continue;
				merged.value[i] = l.value[i];
				merged.known |= bit;
			}
		}
		if (id >= self.parent.len) break;
		id = self.parent[id];
	}
	return merged;
}

fn bool LookValues.flag(&self, int slot) => self.known & (1 << slot) && self.value[slot] != 0;
fn float LookValues.number(&self, int slot, float default_value)
{
	if (!(self.known & (1 << slot))) return default_value;
	float f = bitcast(self.value[slot], float);
	return math::is_finite(f) ? f : default_value;
}
fn uint LookValues.name(&self, int slot, String default_value)
	=> self.known & (1 << slot) ? self.value[slot] : look_name(default_value);

<*
 How `material` (Starfield) is seen through, as NifSkope draws it:
   an effect (an EffectSettingsComponent and a shader route other than
   "Deferred") is blended, its alpha × MaterialOverallAlpha, cut out under
   1/128; additive for the additive blending modes and emissive-only
   effects, not drawn for "None"; VertexColorBlend: colour and alpha × the
   vertex colour;
   otherwise a decal (DecalSettingsComponent.IsDecal) is blended (additive
   for BlendMode "Additive"), its alpha × MaterialOverallAlpha; HasOpacity
   with an AlphaTestThreshold over 0 cuts out pixels with no more alpha
   than it; Blender.UseVertexColor: alpha × the vertex colour's
   VertexColorChannel.
 Alpha comes from the opacity map, else the vertex alpha (MaterialAlpha.starfield).
*>
fn MaterialAlpha? MaterialDb.starfield_alpha(&self, String material)
{
	uint id = self.mats.get(material_key(material))!;
	bool has_alpha;
	bool has_decal;
	bool has_effect;
	bool has_route;
	LookValues a = self.merged_look(id, ALPHA, &has_alpha);
	LookValues d = self.merged_look(id, DECAL, &has_decal);
	LookValues e = self.merged_look(id, EFFECT, &has_effect);
	LookValues r = self.merged_look(id, ROUTE, &has_route);
	MaterialAlpha out = { .starfield = true };
	if (has_effect && r.name(0, "Deferred") != look_name("Deferred"))
	{
		out.blend = true;
		out.test = true;
		out.ref = 2;    // alpha over 1/128
		out.transparency = 1.0f - math::clamp(e.number(4, 1.0f), 0.0f, 1.0f);
		uint mode = e.name(5, "AlphaBlend");
		if (e.flag(2) || e.flag(3) || mode == look_name("Additive") || mode == look_name("SourceSoftAdditive") || mode == look_name("DestinationSoftAdditive"))
		{
			out.add = true;
		}
		else if (mode == look_name("None"))
		{
			out.transparency = 1;
		}
		if (e.flag(0))
		{
			out.vertex_blend = true;
			out.vertex_channel = 4;
		}
		return out;
	}
	if (d.flag(0))
	{
		out.blend = true;
		out.add = d.name(2, "None") == look_name("Additive");
		out.transparency = 1.0f - math::clamp(d.number(1, 1.0f), 0.0f, 1.0f);
	}
	if (a.flag(0))
	{
		float threshold = a.number(1, 1.0f / 3.0f);
		if (threshold > 0)
		{
			out.test = true;
			out.ref = (char)math::clamp(math::floor(threshold * 255.0f) + 1.0f, 1.0f, 255.0f);
		}
		if (a.flag(2))
		{
			uint channel = a.name(3, "Red");
			out.vertex_channel = channel <= 3 ? (char)(channel + 1) : 1;
		}
	}
	return out;
}

<* Every texture of `material`'s layers (needs all_slots), into `out` (allocated with `allocator`). *>
fn void MaterialDb.all_textures(&self, String material, List{String}* out, Allocator allocator)
{
	uint? id = self.mats.get(material_key(material));
	if (catch id) return;
	for (uint layer = 0; layer < MAX_LAYERS; layer++)
	{
		uint? set = self.texture_set(id, layer);
		if (catch set) continue;
		for (uint slot = 0; slot < MAX_TEXTURE_SLOTS; slot++)
		{
			String? name = self.texture(set, slot);
			if (catch name) continue;
			add_unique_string(out, name, allocator);
		}
	}
}

fn void add_unique_string(List{String}* out, String s, Allocator allocator)
{
	foreach (x : *out) if (x == s) return;
	out.push(s.copy(allocator));
}

// ---------------------------------------------------------------- .mat files (JSON)

<*
 The textures of a .mat file (JSON): the colour texture first when the chain
 of the first layer can be followed, then every other file it names.
 Allocated with `allocator`; the parse uses tmem (call it in a @pool).
*>
fn void? mat_file_textures(String json_text, List{String}* out, Allocator allocator)
{
	Object* root = json::tparse(json_text)!;
	Object* objects = root.get("Objects")!;
	if (!objects.is_array()) return BAD_MATERIAL_DB~;
	String? color = json_color_texture(objects);
	if (try color) add_unique_string(out, color, allocator);
	for (sz i = 0; i < objects.get_len(); i++)
	{
		Object* comps = objects.get_at(i).get("Components") ?? null;
		if (!comps || !comps.is_array()) continue;
		for (sz k = 0; k < comps.get_len(); k++)
		{
			Object* c = comps.get_at(k);
			if ((c.get_string("Type") ?? "") != "BSMaterial::MRTextureFile") continue;
			Object* data = c.get("Data") ?? null;
			if (!data) continue;
			String? name = data.get_string("FileName");
			if (try name && name.len) add_unique_string(out, name, allocator);
		}
	}
}

<* The colour texture of a .mat file (tmem), or MATERIAL_NOT_FOUND. *>
fn String? mat_file_color(String json_text)
{
	List{String} names;
	names.init(tmem);
	mat_file_textures(json_text, &names, tmem)!;
	if (!names.len()) return MATERIAL_NOT_FOUND~;
	return names[0];
}

fn Object* json_component(Object* object, String type, int index) @private
{
	Object* comps = object.get("Components") ?? null;
	if (!comps || !comps.is_array()) return null;
	for (sz k = 0; k < comps.get_len(); k++)
	{
		Object* c = comps.get_at(k);
		if ((c.get_string("Type") ?? "") != type) continue;
		if ((c.get_int("Index") ?? 0) != index) continue;
		return c;
	}
	return null;
}

fn Object* json_object(Object* objects, String id) @private
{
	for (sz i = 0; i < objects.get_len(); i++)
	{
		Object* o = objects.get_at(i);
		if ((o.get_string("ID") ?? "") == id) return o;
	}
	return null;
}

fn Object* json_follow(Object* objects, Object* from, String type) @private
{
	if (!from) return null;
	Object* c = json_component(from, type, 0);
	if (!c) return null;
	Object* data = c.get("Data") ?? null;
	if (!data) return null;
	// { "ID": "res:…" }, or nested as { "ID": { "Value": … } } in some exports
	String? id = data.get_string("ID");
	if (catch id) return null;
	return json_object(objects, id);
}

<* The first layer's colour texture: material → layer → material → texture set → MRTextureFile 0. *>
fn String? json_color_texture(Object* objects) @private
{
	Object* root = null;
	for (sz i = 0; i < objects.get_len(); i++)
	{
		Object* o = objects.get_at(i);
		if (!o.has_key("ID"))
		{
			root = o;
			break;
		}
	}
	if (!root && objects.get_len()) root = objects.get_at(0);
	Object* set = json_follow(objects, json_follow(objects, json_follow(objects, root, "BSMaterial::LayerID"), "BSMaterial::MaterialID"), "BSMaterial::TextureSetID");
	if (!set) return MATERIAL_NOT_FOUND~;
	Object* c = json_component(set, "BSMaterial::MRTextureFile", 0);
	if (!c) return MATERIAL_NOT_FOUND~;
	Object* data = c.get("Data") ?? null;
	if (!data) return MATERIAL_NOT_FOUND~;
	return data.get_string("FileName");
}

<*
 The look of `material` (Starfield) beyond its textures: whether its first
 layer's emissive map lights it (an EmissiveSettingsComponent turned on,
 its source layer the first), and its tint (RGB × A). NifSkope also scales
 the light by the exposure settings; the preview doesn't.
*>
fn Look? MaterialDb.starfield_look(&self, String material)
{
	uint id = self.mats.get(material_key(material))!;
	bool has;
	LookValues e = self.merged_look(id, EMISSIVE, &has);
	Look l = look_new();
	if (has && e.flag(0) && e.name(5, "MATERIAL_LAYER_0") == look_name("MATERIAL_LAYER_0"))
	{
		l.sf_emit = true;
		for (int i = 0; i < 4; i++) l.sf_emissive[i] = math::clamp(e.number(i + 1, 1.0f), 0.0f, 1.0f);
	}
	return l;
}

// ---------------------------------------------------------------- .bgsm / .bgem (Fallout 4, Fallout 76)

<*
 The look of a .bgsm (Fallout 4 / 76 lighting material), read field by
 field as NifSkope does, and its maps' paths into `paths` (slices of
 `data`). After the fields both formats share (the environment mapping
 flag at 57 and, before version 10, its mask scale; the greyscale flag),
 the textures: diffuse, normal, smooth-spec, greyscale palette, cube map,
 glow or environment mask, inner layer, wrinkles, displacement (Fallout 4,
 9); Fallout 76 (10, version 17 on): diffuse, normal, smooth-spec,
 greyscale, glow, environment mask, reflectance, lighting, flow, distance.
 Then translucency (version 8 on) or Fallout 4's rim, back light and
 subsurface settings, the specular settings, the root material, emission,
 the model space normal flag, and the glow map flag.
 MATERIAL_NOT_FOUND when it doesn't read as one.
*>
fn Look? bgsm_look(char[] data, String[LightMap::len]* paths)
{
	if (data.len < 64 || (String)data[:4] != "BGSM") return MATERIAL_NOT_FOUND~;
	uint version = bin::read_u32_at(data, 4);
	bool env = data[57] != 0;
	float env_scale = version < 10 ? bitcast(bin::read_u32_at(data, 58), float) : 1.0f;
	sz at = version >= 10 ? 59 : 63;
	bool greyscale = data[at - 1] != 0;
	if (version >= 6) at++;
	bin::Reader r = bin::reader(data);
	r.seek(at)!;
	String[10] tex;
	uint count = version >= 17 ? 10 : 9;
	for (uint i = 0; i < count; i++)
	{
		uint len = r.u32()!;
		if (len >= 260) return MATERIAL_NOT_FOUND~;
		String s = (String)r.bytes((sz)len)!;
		while (s.len && s[^1] == 0) s = s[:s.len - 1];
		if (s.len && (!printable(s) || !s.to_lower_tcopy().ends_with(".dds"))) return MATERIAL_NOT_FOUND~;
		tex[i] = s;
	}
	Look l = look_new();
	l.smooth_spec = true;
	l.glow_add = true;
	r.skip(1)!;   // editor alpha reference
	bool backlight_on;
	float backlight_power;
	if (version >= 8)
	{
		r.skip(3 + 12 + 8)!;   // translucency
	}
	else
	{
		r.skip(1 + 4)!;   // rim lighting (NifSkope doesn't draw it) and its power
		backlight_power = bgsm_float(&r, 0, 0, 1)!;
		bool subsurface = r.u8()! != 0;
		float rolloff = bgsm_float(&r, 0, 0, 10)!;
		if (subsurface) l.effect1 = rolloff;
	}
	l.spec = r.u8()! != 0;
	for (int i = 0; i < 3; i++) l.spec_color[i] = bgsm_float(&r, 1, 0, 1)!;
	l.spec_strength = bgsm_float(&r, 1, 0, 10)!;
	l.gloss = bgsm_float(&r, 1, 0, 1)!;
	r.skip((sz)(4 + 12 + (version < 10 ? 4 : 0) + 8))!;   // fresnel power, wetness
	bool pbr = version > 2 && r.u8()! != 0;
	if (version >= 9) r.skip(5)!;   // porosity
	r.skip((sz)r.u32()!)!;   // root material
	r.skip(1)!;   // anisotropic lighting
	l.emit = r.u8()! != 0;
	float[3] emissive = { 1, 1, 1 };
	if (l.emit) for (int i = 0; i < 3; i++) emissive[i] = bgsm_float(&r, 0, 0, 1)!;
	float mult = bgsm_float(&r, 1, 0, 100)!;
	for (int i = 0; i < 3; i++) l.emissive[i] = emissive[i] * mult;
	l.model_space = r.u8()! != 0;
	r.skip(1)!;   // external emittance
	if (version >= 12) r.skip(4)!;
	if (version >= 13) r.skip(13)!;
	if (version < 8) backlight_on = r.u8()! != 0;
	r.skip(5)!;   // shadows, dissolve, shadow mask
	bool glow_map = r.u8()! != 0;
	if (version < 7) r.skip(2)!;
	r.skip(1 + 12 + 4)!;   // hair tint (NifSkope doesn't draw it), tree, face, skin tint, tessellation
	if (version < 3) r.skip(20)!;
	float palette_scale = bgsm_float(&r, 1, 0, 1)!;

	if (backlight_on) l.backlight_power = backlight_power;
	l.palette = greyscale && tex[3].len > 0;
	l.palette_scale = palette_scale;
	l.env = env || pbr || version >= 17;
	l.env_scale = math::is_finite(env_scale) ? math::clamp(env_scale, 0.0f, 10.0f) : 1;
	(*paths) = {};
	if (l.spec && version < 17) (*paths)[LightMap.SPECULAR.ordinal] = tex[2];
	if (l.palette) (*paths)[LightMap.PALETTE.ordinal] = tex[3];
	if (version >= 17)
	{
		l.f76_pbr = true;
		if (glow_map) (*paths)[LightMap.GLOW.ordinal] = tex[4];
		if (l.spec)
		{
			(*paths)[LightMap.REFLECT.ordinal] = tex[6];
			(*paths)[LightMap.LIGHTING.ordinal] = tex[7];
		}
	}
	else
	{
		if (glow_map) (*paths)[LightMap.GLOW.ordinal] = tex[5];
		if (l.env) (*paths)[LightMap.CUBE.ordinal] = tex[4];
		if (l.env && !glow_map) (*paths)[LightMap.ENV_MASK.ordinal] = tex[5];
	}
	return l;
}

<* A float of a .bgsm, kept to [lo, hi] (`otherwise` when it isn't a number). *>
fn float? bgsm_float(bin::Reader* r, float otherwise, float lo, float hi) @private
{
	float f = bitcast(r.u32()!, float);
	return math::is_finite(f) ? math::clamp(f, lo, hi) : otherwise;
}

<*
 The texture paths of a .bgsm / .bgem file: its sized strings ending in
 ".dds" (the format's layout changes with its version; the strings don't).
*>
fn void bgsm_textures(char[] data, List{String}* out, Allocator allocator)
{
	if (data.len < 8) return;
	sz i = 4;
	while (i + 4 < data.len)
	{
		uint len = bin::read_u32_at(data, i);
		if (len >= 6 && len < 260 && i + 4 + len <= data.len)
		{
			String s = (String)data[i + 4:len];
			while (s.len && s[^1] == 0) s = s[:s.len - 1];
			if (s.len >= 5 && printable(s) && s.to_lower_tcopy().ends_with(".dds"))
			{
				add_unique_string(out, s, allocator);
				i += 4 + (sz)len;
				continue;
			}
		}
		i++;
	}
}

<*
 The colour texture of a .bgsm (its diffuse map) or .bgem (its base map), as
 written; "" if it has none. The first texture follows the fields shared by
 both formats, whose size depends on the version: 60 bytes from version 10
 on (Fallout 76), 63 before (Fallout 4). Should that not hold, the first
 texture found that isn't a normal map stands in.
*>
fn String? bgsm_color(char[] data)
{
	if (data.len < 64 || !is_bgsm_data(data)) return MATERIAL_NOT_FOUND~;
	if (try s = bgsm_slot(data, 0)) return s;
	List{String} all;
	all.init(tmem);
	bgsm_textures(data, &all, tmem);
	foreach (t : all)
	{
		String lower = t.to_lower_tcopy();
		if (!lower.ends_with("_n.dds") && !lower.ends_with("_s.dds")) return t;
	}
	return MATERIAL_NOT_FOUND~;
}

<*
 The texture `n` of a .bgsm / .bgem in the order the file writes them
 (.bgsm: 0 diffuse, 1 normal, 2 smoothness and specular; .bgem: 0 base,
 1 grayscale, 2 environment, 3 normal); "" when that slot is empty.
 MATERIAL_NOT_FOUND when the layout isn't the one expected.
*>
fn String? bgsm_slot(char[] data, uint n)
{
	if (data.len < 64 || !is_bgsm_data(data)) return MATERIAL_NOT_FOUND~;
	uint version = bin::read_u32_at(data, 4);
	sz at = version >= 10 ? 60 : (version >= 6 ? 64 : 63);
	for (uint i = 0; i <= n; i++)
	{
		if (at + 4 > data.len) return MATERIAL_NOT_FOUND~;
		uint len = bin::read_u32_at(data, at);
		if (len >= 260 || at + 4 + len > data.len) return MATERIAL_NOT_FOUND~;
		String s = (String)data[at + 4:len];
		while (s.len && s[^1] == 0) s = s[:s.len - 1];
		if (s.len && (!printable(s) || !s.to_lower_tcopy().ends_with(".dds"))) return MATERIAL_NOT_FOUND~;
		if (i == n) return s;
		at += 4 + (sz)len;
	}
	return MATERIAL_NOT_FOUND~;
}

<* Starts as a .bgsm ("BGSM") or .bgem ("BGEM") does. *>
fn bool is_bgsm_data(char[] data) => data.len >= 4 && ((String)data[:4] == "BGSM" || (String)data[:4] == "BGEM");

<* How a material lets its surface be seen through. *>
struct MaterialAlpha
{
	bool blend;     // laid over what is behind by its alpha
	bool test;      // pixels under `ref` cut out
	char ref;
	float transparency;   // 1 - a .bgsm's alpha (a .bgem's is its colour's alpha: 0 here)
	// Starfield (MaterialDb.starfield_alpha)
	bool starfield;       // alpha from the opacity map, else the vertex alpha (never the colour texture's)
	bool add;             // blended by adding its light
	char vertex_channel;  // alpha × this channel of the vertex colour + 1 (1 red … 4 alpha); 0: none
	bool vertex_blend;    // an effect's colour × the vertex colour
}

<*
 The alpha settings of a .bgsm / .bgem, from the fields both formats share
 (the same place in every version): after the signature, version, tile
 flags, UV offset and scale (4 floats) and alpha (a float), the blend flag
 and its two blend factors (32: a byte, two u32), the test threshold (41)
 and the test flag (42). The game takes these, not the shape's
 NiAlphaProperty.
*>
fn MaterialAlpha? bgsm_alpha(char[] data)
{
	if (data.len < 64 || !is_bgsm_data(data)) return MATERIAL_NOT_FOUND~;
	float alpha = data[3] == 'M' ? bitcast(bin::read_u32_at(data, 28), float) : 1.0f;
	if (!(alpha >= 0)) alpha = 1;   // NaN
	return { .blend = data[32] != 0, .ref = data[41], .test = data[42] != 0, .transparency = 1.0f - math::min(alpha, 1.0f) };
}

<* An effect material's look: its colour (RGB × its scale; A its alpha) and falloff. *>
struct EffectMaterial
{
	float[4] color;
	bool falloff;
	float[4] falloff_params;   // start and stop angle (cosines), start and stop opacity
}

<*
 The look of a .bgem (an effect material). After the shared fields, whose
 alpha (28) is its opacity: its textures (base, grayscale, environment,
 normal, environment mask; from version 11 also specular, lighting and
 glow; version 22, Fallout 76's, has two more), a few environment mapping
 fields (none in Fallout 4's version 2, six bytes in version 22), then six
 flags (blood, effect lighting, falloff, falloff colour, grayscale to
 palette alpha, soft), the base colour (3 floats) and its scale, and the
 falloff's start and stop angle and opacity.
 Only versions 2 and 22 were seen: the layout expected for the version is
 tried first, then the others, and the first that reads as one (flags 0 or
 1, values in range) is taken. MATERIAL_NOT_FOUND when none does.
*>
fn EffectMaterial? bgem_effect(char[] data)
{
	if (data.len < 64 || (String)data[:4] != "BGEM") return MATERIAL_NOT_FOUND~;
	uint version = bin::read_u32_at(data, 4);
	sz start = version >= 10 ? 60 : (version >= 6 ? 64 : 63);
	// (textures, bytes before the flags): the version's own first
	uint[2][3] layouts;
	if (version >= 21)
	{
		layouts = { { 10, 6 }, { 8, 5 }, { 5, 0 } };
	}
	else if (version >= 10)
	{
		layouts = { { 8, 5 }, { 10, 6 }, { 5, 0 } };
	}
	else
	{
		layouts = { { 5, 0 }, { 8, 5 }, { 10, 6 } };
	}
	foreach (layout : layouts)
	{
		if (try e = bgem_effect_at(data, start, layout[0], layout[1])) return e;
	}
	return MATERIAL_NOT_FOUND~;
}

fn EffectMaterial? bgem_effect_at(char[] data, sz at, uint textures, uint gap) @private
{
	for (uint i = 0; i < textures; i++)
	{
		if (at + 4 > data.len) return MATERIAL_NOT_FOUND~;
		uint len = bin::read_u32_at(data, at);
		if (len == 0 || len >= 260 || at + 4 + len > data.len || data[at + 4 + len - 1] != 0) return MATERIAL_NOT_FOUND~;
		at += 4 + (sz)len;
	}
	at += gap;
	if (at + 6 + 8 * 4 > data.len) return MATERIAL_NOT_FOUND~;
	for (sz i = 0; i < 6; i++) if (data[at + i] > 1) return MATERIAL_NOT_FOUND~;
	bool falloff = data[at + 2] != 0;
	at += 6;
	float[8] f;
	for (int i = 0; i < 8; i++) f[i] = bitcast(bin::read_u32_at(data, at + (sz)i * 4), float);
	// colour, scale, start and stop angle, start and stop opacity: in range, or not this layout
	foreach (x : f) if (!math::is_finite(x)) return MATERIAL_NOT_FOUND~;
	for (int i = 0; i < 3; i++) if (f[i] < -0.01f || f[i] > 1.01f) return MATERIAL_NOT_FOUND~;
	if (f[3] < 0 || f[3] > 1000) return MATERIAL_NOT_FOUND~;
	for (int i = 4; i < 8; i++) if (f[i] < -1.01f || f[i] > 1.01f) return MATERIAL_NOT_FOUND~;
	float alpha = bitcast(bin::read_u32_at(data, 28), float);
	EffectMaterial e;
	for (int i = 0; i < 3; i++) e.color[i] = math::clamp(f[i], 0.0f, 1.0f) * f[3];
	e.color[3] = math::is_finite(alpha) ? math::clamp(alpha, 0.0f, 1.0f) : 1;
	e.falloff = falloff;
	e.falloff_params = { f[4], f[5], f[6], f[7] };
	return e;
}

fn bool printable(String s) @private
{
	foreach (c : s) if (c < 32 || c > 126) return false;
	return true;
}
