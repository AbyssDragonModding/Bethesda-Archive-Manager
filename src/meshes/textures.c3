<*
 Finds and decodes a model's textures, for the preview.

 A texture path from a .nif ("textures\armor\iron\cuirass.dds", sometimes
 without "textures\" or with "data\" in front) is looked for where the game
 would find it, in the model's Data folder:
   1. the archive the model came from (a mod's archive often holds both);
   2. a loose file under the Data folder (loose files win in the game too);
   3. the other archives of that folder (.bsa / .ba2). Their texture names are
      indexed once per folder (opening every archive takes a moment the first
      time); the archive holding a texture is opened again to read it. When
      several hold the same texture, the one whose name sorts last wins, a
      stand-in for the load order the preview can't know.
 Each texture is decoded at a small mip level (TEXTURE_SIZE): enough for the
 preview, and fast.

 The same index finds a Starfield model's .mesh files (geometries\) and its
 materials (materials\: .mat files, and the material databases, .cdb). A
 Starfield part names a material, not a texture: its colour texture is
 looked up first in a .mat file of that name, then in the databases
 (materials.c3), which are read once per Data folder.
*>
module bam::meshes;
import std::io, std::io::file, std::collections::list, std::collections::map, std::thread, std::sort, std::math;
import bam::formats, bam::formats::dds, bam::textures, bam::core::detection, bam::platform;

const uint TEXTURE_SIZE = 256;

<*
 Finds, decodes (at `size` or the next mip level above) and attaches the
 textures of `m`'s parts; returns how many textures were found.
*>
fn uint load_textures(Mesh* m, String data_dir, Archive* own, uint size = TEXTURE_SIZE)
{
	uint found;
	@pool()
	{
		// Fallout 4 / 76: the alpha settings of each .bgsm / .bgem file (parts sharing a texture may differ in them)
		foreach (&part : m.parts)
		{
			if (!is_bgsm(part.material) || part.material_alpha || part.material_effect) continue;
			char[]? bytes = find_file(normalize_material_path(part.material), data_dir, own);
			if (catch bytes) continue;
			if (try alpha = bgsm_alpha(bytes)) m.set_alpha(part.material, alpha);
			if (try effect = bgem_effect(bytes)) m.set_effect(part.material, effect);
		}
		// Starfield: how each material is seen through (its alpha test, blending, vertex alpha; effects)
		foreach (&part : m.parts)
		{
			if (!part.material.len || is_bgsm(part.material) || part.material_alpha) continue;
			MaterialAlpha? alpha = material_starfield_alpha(part.material, data_dir);
			if (catch alpha) continue;
			m.set_alpha(part.material, alpha);
		}
		// Starfield: whether each material is tinted by the vertex colours
		if (m.col.len())
		{
			foreach (&part : m.parts)
			{
				if (!part.material.len || is_bgsm(part.material) || part.material_tint || part.vertex_use != NONE) continue;
				VertexTintMode? mode = material_vertex_tint(part.material, data_dir);
				if (catch mode) continue;
				switch (mode)
				{
					case MULTIPLY: m.set_vertex_use(part.material, MULTIPLY);
					case LERP: m.set_vertex_use(part.material, LERP);
					case NONE: m.set_vertex_use(part.material, NONE);
				}
			}
		}
		List{String} done;
		done.init(tmem);
		foreach (&part : m.parts)
		{
			String key = part.key();
			if (!key.len) continue;
			bool seen;
			foreach (d : done) if (d == key) seen = true;
			if (seen) continue;
			done.push(key);
			String tex = part.texture;
			if (!tex.len && is_bgsm(part.material))
			{
				// Fallout 4 / 76: the colour texture of the .bgsm / .bgem file
				char[]? bytes = find_file(normalize_material_path(part.material), data_dir, own);
				if (catch bytes) continue;
				String? color = bgsm_color(bytes);
				if (catch color) continue;
				if (!color.len) continue;
				tex = color;
			}
			if (!tex.len)
			{
				String? color = material_color(part.material, data_dir, own);
				if (catch color)
				{
					// no colour texture: a flat colour, drawn as a one-pixel texture
					char[4]? flat = material_flat_color(part.material, data_dir);
					if (catch flat) continue;
					char[] px = alloc::new_array(m.allocator, char, 4);
					px[..] = flat[..];
					m.attach(key, { px, 1, 1 });
					found++;
					continue;
				}
				tex = color;
			}
			char[]? bytes = find_file(normalize_texture_path(tex), data_dir, own);
			if (catch bytes) continue;
			textures::Image? img = textures::decode_for_view(bytes, size, tmem);
			if (catch img) continue;
			char[] rgba = alloc::new_array(m.allocator, char, img.px.len);
			rgba[..] = img.px[..];
			m.attach(key, { rgba, img.width, img.height });
			found++;
		}
	};
	return found;
}

<*
 Finds, decodes and attaches the lighting maps of `m`'s parts (the large
 preview), and the looks their material files give (Mesh.set_look). Every
 map the part's shader reads (see LightMap): the normal map for every game
 (the older games' named after the texture, "x_n.dds"); the specular,
 glow, height, environment (a cube map; the game's default one when the
 model names none) and mask, and the rest the model or its material
 names; Oblivion's glow map named after the texture ("x_g.dds"); for
 Starfield the opacity, roughness, metalness (a one-pixel map when the
 material gives a flat value), occlusion, height and emissive maps of the
 material's first layer. Returns how many maps were found.
*>
fn uint load_maps(Mesh* m, String data_dir, Archive* own, uint size = TEXTURE_SIZE)
{
	uint found;
	@pool()
	{
		List{String} done;
		done.init(tmem);
		foreach (&part : m.parts)
		{
			String key = part.key();
			if (!key.len) continue;
			bool seen;
			foreach (d : done) if (d == key) seen = true;
			if (seen) continue;
			done.push(key);
			bool starfield = m.pbr && part.material.len && !is_bgsm(part.material);
			String[LightMap::len] paths = part.map_path;
			// the normal map's path
			String normal = part.normal;
			if (is_bgsm(part.material))
			{
				char[]? bytes = find_file(normalize_material_path(part.material), data_dir, own);
				if (try bytes)
				{
					bool effect = part.material[^5..].to_lower_tcopy() == ".bgem";
					if (!normal.len) normal = bgsm_slot(bytes, effect ? 3 : 1) ?? "";
					// a lighting material's look and maps replace the model's
					String[LightMap::len] from_material;
					if (try look = bgsm_look(bytes, &from_material))
					{
						m.set_look(part.material, look);
						paths = from_material;
					}
				}
			}
			if (!normal.len && starfield) normal = material_slot(part.material, data_dir, 1) ?? "";
			if (!normal.len && part.texture.len)
			{
				// older games: the normal map sits next to the texture ("x.dds" → "x_n.dds")
				String tex = normalize_texture_path(part.texture);
				normal = string::tformat("%s_n.dds", tex[:tex.len - 4]);
			}
			if (normal.len && attach_map_file(m, key, NORMAL, normal, data_dir, own, size, part.look.spec_needs_alpha)) found++;
			if (starfield)
			{
				found += load_starfield_maps(m, part, data_dir, own, size);
				continue;
			}
			Look look = part.look;
			// Oblivion: the glow map named after the texture
			if (look.glow_guess && !paths[LightMap.GLOW.ordinal].len && part.texture.len)
			{
				String tex = normalize_texture_path(part.texture);
				paths[LightMap.GLOW.ordinal] = string::tformat("%s_g.dds", tex[:tex.len - 4]);
			}
			foreach (kind : LightMap::values)
			{
				switch (kind)
				{
					case NORMAL:
					case ROUGHNESS:
					case METALNESS:
					case OPACITY:
					case OCCLUSION:
						continue;
					case CUBE:
						if (!look.env) continue;
						String cube = paths[LightMap.CUBE.ordinal];
						if (cube.len && attach_cube_file(m, key, cube, data_dir, own))
						{
							found++;
						}
						else if (attach_cube_file(m, key, look.smooth_spec || look.f76_pbr ? DEFAULT_CUBE_FO4 : DEFAULT_CUBE_SKYRIM, data_dir, own))
						{
							found++;
						}
					default:
						String path = paths[kind.ordinal];
						if (path.len && attach_map_file(m, key, kind, path, data_dir, own, size)) found++;
				}
			}
		}
	};
	return found;
}

// the environments NifSkope shows when a model names none
const String DEFAULT_CUBE_SKYRIM @private = "textures\\cubemaps\\bleakfallscube_e.dds";
const String DEFAULT_CUBE_FO4 @private = "textures\\shared\\cubemaps\\mipblur_defaultoutside1.dds";

<*
 A Starfield part's maps from its material's first layer (slots 2 to 7:
 opacity, roughness, metalness, occlusion, height, emissive) and its look
 (emission). Returns how many were found.
*>
fn uint load_starfield_maps(Mesh* m, Part* part, String data_dir, Archive* own, uint size) @private
{
	uint found;
	String key = part.key();
	// the opacity map (only a texture: a flat value cuts nothing out)
	String? opacity = material_slot(part.material, data_dir, 2);
	if (try opacity && attach_map_file(m, key, OPACITY, opacity, data_dir, own, size)) found++;
	LightMap[3] kinds = { ROUGHNESS, METALNESS, OCCLUSION };
	uint[3] slots = { 3, 4, 5 };
	foreach (i, kind : kinds)
	{
		String? path = material_slot(part.material, data_dir, slots[i]);
		if (try path)
		{
			if (attach_map_file(m, key, kind, path, data_dir, own, size)) found++;
			continue;
		}
		char[4]? flat = material_flat_slot(part.material, data_dir, slots[i]);
		if (catch flat) continue;
		char[] px = alloc::new_array(m.allocator, char, 4);
		px[..] = flat[..];
		m.attach_map(key, kind, { px, 1, 1 });
		found++;
	}
	Look look = material_starfield_look(part.material, data_dir) ?? look_new();
	String? height = material_slot(part.material, data_dir, 6);
	if (try height && attach_map_file(m, key, HEIGHT, height, data_dir, own, size))
	{
		look.parallax = true;
		found++;
	}
	if (look.sf_emit)
	{
		String? emissive = material_slot(part.material, data_dir, 7);
		if (try emissive && attach_map_file(m, key, GLOW, emissive, data_dir, own, size)) found++;
	}
	m.set_look(part.material, look);
	return found;
}

fn bool attach_map_file(Mesh* m, String key, LightMap kind, String path, String data_dir, Archive* own, uint size, bool no_alpha_masks = false) @private
{
	char[]? bytes = find_file(normalize_texture_path(path), data_dir, own);
	if (catch bytes) return false;
	textures::Image? img = textures::decode_for_view(bytes, size, tmem);
	if (catch img) return false;
	char[] rgba = alloc::new_array(m.allocator, char, img.px.len);
	rgba[..] = img.px[..];
	if (kind == NORMAL && no_alpha_masks)
	{
		// the older games take the highlight mask from the normal map's alpha: none when its file stores no alpha
		bool alpha = textures::format_has_alpha(dds::parse(bytes).dxgi) ?? true;
		if (!alpha) for (sz i = 3; i < rgba.len; i += 4) rgba[i] = 0;
	}
	m.attach_map(key, kind, { rgba, img.width, img.height });
	return true;
}

const uint CUBE_SIZE @private = 64;

<*
 Finds and attaches the cube map `path` (its six faces, +X −X +Y −Y +Z −Z,
 one under another, at CUBE_SIZE or the next mip level above): an
 environment is blurry and only reflected, so it needn't be larger.
*>
fn bool attach_cube_file(Mesh* m, String key, String path, String data_dir, Archive* own) @private
{
	char[]? bytes = find_file(normalize_texture_path(path), data_dir, own);
	if (catch bytes) return false;
	DdsInfo? info = dds::parse(bytes);
	if (catch info) return false;
	if (!info.cubemap) return false;
	uint level = 0;
	while (level + 1 < info.mips && math::max(info.width >> (level + 1), info.height >> (level + 1)) >= CUBE_SIZE) level++;
	uint w = math::max(1u, info.width >> level);
	uint h = math::max(1u, info.height >> level);
	ulong face = 0;
	for (uint i = 0; i < info.mips; i++) face += dds::mip_size(info.dxgi, info.width, info.height, i);
	ulong before = 0;
	for (uint i = 0; i < level; i++) before += dds::mip_size(info.dxgi, info.width, info.height, i);
	char[] rgba = alloc::new_array(m.allocator, char, (sz)w * h * 4 * 6);
	for (uint f = 0; f < 6; f++)
	{
		ulong at = info.header_size + face * f + before;
		if (at >= bytes.len)
		{
			alloc::free(m.allocator, rgba.ptr);
			return false;
		}
		textures::Image? img = textures::decode(info.dxgi, bytes[(sz)at..], w, h, tmem);
		if (catch img)
		{
			alloc::free(m.allocator, rgba.ptr);
			return false;
		}
		rgba[(sz)w * h * 4 * f : (sz)w * h * 4] = img.px[..];
	}
	m.attach_map(key, CUBE, { rgba, w, h * 6 });
	return true;
}

<* The texture in `slot` of a Starfield material (tmem), from the game's material databases. *>
fn String? material_slot(String material, String data_dir, uint slot) @private
{
	if (!data_dir.len) return MATERIAL_NOT_FOUND~;
	String key = normalize_material_path(material);
	material_lock.lock();
	defer material_lock.unlock();
	load_material_dbs(data_dir, true);
	foreach (&db : material_dbs)
	{
		if (!db.has(key)) continue;
		String name = db.slot_texture(key, slot)!;
		return name.tcopy();
	}
	return MATERIAL_NOT_FOUND~;
}

<* The flat value of `slot` of a Starfield material, from the databases. *>
fn char[4]? material_flat_slot(String material, String data_dir, uint slot) @private
{
	if (!data_dir.len) return MATERIAL_NOT_FOUND~;
	String key = normalize_material_path(material);
	material_lock.lock();
	defer material_lock.unlock();
	load_material_dbs(data_dir, true);
	foreach (&db : material_dbs)
	{
		if (!db.has(key)) continue;
		return db.flat_slot(key, slot);
	}
	return MATERIAL_NOT_FOUND~;
}

<* Whether `material` is a Fallout 4 / 76 material file (.bgsm / .bgem). *>
fn bool is_bgsm(String material)
{
	if (material.len < 5) return false;
	String ext = material[^5..].to_lower_tcopy();
	return ext == ".bgsm" || ext == ".bgem";
}

<* How many different textures (or Starfield materials) the parts name. *>
fn uint texture_count(Mesh* m)
{
	uint n;
	foreach (i, &p : m.parts)
	{
		String key = p.key();
		if (!key.len) continue;
		bool before;
		for (sz j = 0; j < i; j++) if (m.parts[j].key() == key) before = true;
		if (!before) n++;
	}
	return n;
}

<* Where a Starfield model's .mesh files are looked for (GeometryReader context). *>
struct GeometrySource
{
	String data_dir;   // "" unknown
	Archive* own;      // the model's archive (may be null)
}

<* A GeometryReader for `load`: `ctx` is a GeometrySource*. *>
fn char[]? read_geometry(void* ctx, String path)
{
	GeometrySource* src = ctx;
	return find_file(path, src.data_dir, src.own);
}

<*
 The colour texture of a Starfield material (tmem; as named: "Data\Textures\…"):
 from a .mat file of that name (a mod's), else from the game's material databases.
*>
fn String? material_color(String material, String data_dir, Archive* own)
{
	String key = normalize_material_path(material);
	char[]? json_text = find_file(key, data_dir, own);
	if (try json_text)
	{
		String? c = mat_file_color((String)json_text);
		if (try c) return c;
	}
	if (!data_dir.len) return MATERIAL_NOT_FOUND~;
	material_lock.lock();
	defer material_lock.unlock();
	load_material_dbs(data_dir, false);
	foreach (&db : material_dbs)
	{
		String? c = db.color_texture(key);
		if (try c) return c.tcopy();
	}
	return MATERIAL_NOT_FOUND~;
}

<* How a Starfield material's first layer is tinted by the vertex colours (from the databases). *>
fn VertexTintMode? material_vertex_tint(String material, String data_dir)
{
	if (!data_dir.len) return MATERIAL_NOT_FOUND~;
	String key = normalize_material_path(material);
	material_lock.lock();
	defer material_lock.unlock();
	load_material_dbs(data_dir, false);
	foreach (&db : material_dbs)
	{
		if (!db.has(key)) continue;
		return db.vertex_tint_mode(key);
	}
	return MATERIAL_NOT_FOUND~;
}

<* The look of a Starfield material beyond its textures: its emission (from the databases). *>
fn Look? material_starfield_look(String material, String data_dir)
{
	if (!data_dir.len) return MATERIAL_NOT_FOUND~;
	String key = normalize_material_path(material);
	material_lock.lock();
	defer material_lock.unlock();
	load_material_dbs(data_dir, false);
	foreach (&db : material_dbs)
	{
		if (!db.has(key)) continue;
		return db.starfield_look(key);
	}
	return MATERIAL_NOT_FOUND~;
}

<* How a Starfield material is seen through (from the databases). *>
fn MaterialAlpha? material_starfield_alpha(String material, String data_dir)
{
	if (!data_dir.len) return MATERIAL_NOT_FOUND~;
	String key = normalize_material_path(material);
	material_lock.lock();
	defer material_lock.unlock();
	load_material_dbs(data_dir, false);
	foreach (&db : material_dbs)
	{
		if (!db.has(key)) continue;
		return db.starfield_alpha(key);
	}
	return MATERIAL_NOT_FOUND~;
}

<* The flat colour of a Starfield material without a colour texture (from the databases). *>
fn char[4]? material_flat_color(String material, String data_dir)
{
	if (!data_dir.len) return MATERIAL_NOT_FOUND~;
	String key = normalize_material_path(material);
	material_lock.lock();
	defer material_lock.unlock();
	load_material_dbs(data_dir, false);
	foreach (&db : material_dbs)
	{
		if (!db.has(key)) continue;
		return db.flat_color(key);
	}
	return MATERIAL_NOT_FOUND~;
}

<*
 Every texture a Starfield material names (all its layers' maps), into `out`
 (allocated with `allocator`): from its .mat file, else the databases.
 Returns whether the material was found.
*>
fn bool material_textures(String material, String data_dir, Archive* own, List{String}* out, Allocator allocator)
{
	String key = normalize_material_path(material);
	@pool()
	{
		char[]? json_text = find_file(key, data_dir, own);
		if (try json_text)
		{
			if (try mat_file_textures((String)json_text, out, allocator)) return true;
		}
	};
	if (!data_dir.len) return false;
	material_lock.lock();
	defer material_lock.unlock();
	load_material_dbs(data_dir, true);
	foreach (&db : material_dbs)
	{
		if (!db.has(key)) continue;
		db.all_textures(key, out, allocator);
		return true;
	}
	return false;
}

<*
 "Textures/Armor/x.dds", "armor\x.dds", "data\textures\armor\x.dds" → "textures\armor\x.dds" (tmem).
 Another extension becomes .dds: Morrowind's models name .tga / .bmp files,
 and the game loads the .dds of the same name instead.
*>
fn String normalize_texture_path(String path)
{
	String p = path.to_lower_tcopy();
	char[] c = (char[])p;
	foreach (&ch : c) if (*ch == '/') *ch = '\\';
	while (p.len && p[0] == '\\') p = p[1..];
	if (p.starts_with("data\\")) p = p[5..];
	if (!p.starts_with("textures\\")) p = string::tformat("textures\\%s", p);
	if (!p.ends_with(".dds"))
	{
		sz dot = p.rindex_of_char('.') ?? 0;
		sz slash = p.rindex_of_char('\\') ?? 0;
		if (dot > slash) p = p[:dot];
		p = string::tformat("%s.dds", p);
	}
	return p;
}

<*
 The bytes (tmem) of the file `key` (an archive path, normalized:
 "textures\…", "geometries\…", "materials\…"): in `own`, loose in
 `data_dir`, or in the other archives of `data_dir`.
*>
fn char[]? find_file(String key, String data_dir, Archive* own)
{
	if (own)
	{
		for (sz i = 0; i < own.len(); i++)
		{
			if (own.entries[i].path == key) return own.read(tmem, i);
		}
	}
	if (!data_dir.len) return formats::ENTRY_OUT_OF_RANGE~;
	foreach (dir : data_dir.tsplit(";"))
	{
		if (!dir.len) continue;
		if (dir == PROJECT_FILES)
		{
			String? listed = project_file(key);
			if (try listed && file::is_file(listed)) return file::load(tmem, listed);
			continue;
		}
		// Linux: the folder may say "Textures\Armor" where the key says "textures\armor"
		String? loose = platform::find_nocase(tmem, dir, key);
		if (try loose && file::is_file(loose)) return file::load(tmem, loose);
	}

	String archive;
	sz index;
	{
		index_lock.lock();
		defer index_lock.unlock();
		build_index(archive_dir(data_dir));
		FileLoc? loc = index_map.get(key);
		if (catch loc) return formats::ENTRY_OUT_OF_RANGE~;
		archive = index_archives[loc.archive].tcopy();
		index = loc.index;
	}
	if (own && own.file_path == archive) return formats::ENTRY_OUT_OF_RANGE~;   // looked at already
	Archive* a = formats::open(archive)!;
	defer a.close();
	if (index >= a.len() || a.entries[index].path != key) return formats::ENTRY_OUT_OF_RANGE~;   // changed since
	return a.read(tmem, index);
}

<*
 Where `key` (normalized) is found in the archives of `data_dir`: the
 archive's full path (tmem) and the entry's index, or ENTRY_OUT_OF_RANGE.
*>
fn String? locate_file(String key, String data_dir, sz* index)
{
	if (!data_dir.len) return formats::ENTRY_OUT_OF_RANGE~;
	index_lock.lock();
	defer index_lock.unlock();
	build_index(archive_dir(data_dir));
	FileLoc? loc = index_map.get(key);
	if (catch loc) return formats::ENTRY_OUT_OF_RANGE~;
	*index = loc.index;
	return index_archives[loc.archive].tcopy();
}

// ---------------------------------------------------------------- the index of a Data folder's files

<*
 The folder whose archives (and Starfield's material databases) are looked
 in. `data_dir` may list several folders split by ';' (a project's folder,
 then its game's Data folder): loose files are looked for in each in turn,
 archives only in the last, since indexing a folder's archives is costly
 and only one index is kept.
*>
fn String archive_dir(String data_dir)
{
	sz? at = data_dir.rindex_of_char(';');
	String last = data_dir;
	if (try at) last = data_dir[at + 1..];
	return last == PROJECT_FILES ? "" : last;
}

// ---------------------------------------------------------------- a project's files

<*
 PROJECT_FILES among the folders of a `data_dir` stands for the files of the
 project open in the app: each sits on disk where it was added from (its
 mod folder, or anywhere for a file dropped in), under the path it will have
 in the archive, which a rename can change. So a model's textures and
 materials are found by that path, as the game will find them once built.
 The GUI hands the list over (set_project_files) before looking.
*>
const String PROJECT_FILES = "@project";

Mutex project_lock @private;
HashMap{String, String} project_files @private;   // archive path (lower case, '\') → file on disk; heap

fn void init_project_lock() @init @private
{
	(void)project_lock.init();
}

<* Takes the project's files: `paths[i]` (archive paths, any case) is on disk at `files[i]`. *>
fn void set_project_files(String[] paths, String[] files)
{
	project_lock.lock();
	defer project_lock.unlock();
	clear_project_files_locked();
	project_files.init(mem);
	foreach (i, path : paths)
	{
		if (i >= files.len) break;
		String key = path.to_lower_tcopy();   // the map keeps a copy of its own
		foreach (&ch : (char[])key) if (*ch == '/') *ch = '\\';
		if (project_files.has_key(key)) continue;
		project_files.set(key, files[i].copy(mem));
	}
}

<* Forgets the project's files (it closed). *>
fn void clear_project_files()
{
	project_lock.lock();
	defer project_lock.unlock();
	clear_project_files_locked();
}

fn void clear_project_files_locked() @private
{
	if (!project_files.is_initialized()) return;
	project_files.@each(; String k, String v)
	{
		free(v.ptr);   // the keys are the map's own
	};
	project_files.free();
	project_files = {};   // free() leaves it marked as initialized
}

<* Where the project's file `key` (normalized) is on disk (tmem). *>
fn String? project_file(String key) @private
{
	project_lock.lock();
	defer project_lock.unlock();
	if (!project_files.is_initialized()) return formats::ENTRY_OUT_OF_RANGE~;
	String? file = project_files.get(key);
	if (catch file) return formats::ENTRY_OUT_OF_RANGE~;
	return file.tcopy();
}

<* The folders of a Data folder whose files the index holds. *>
fn bool indexed(String p) @private
{
	if (p.starts_with("textures\\")) return p.ends_with(".dds");
	return p.starts_with("geometries\\") || p.starts_with("materials\\");
}

struct FileLoc @private
{
	uint archive;   // in index_archives
	uint index;     // entry in it
}

Mutex index_lock @private;
bool index_lock_ready @private;
String index_dir @private;                  // the folder indexed ("" none)
List{String} index_archives @private;       // full paths
HashMap{String, FileLoc} index_map @private; // file path → where it is
List{String} index_dbs @private;            // the material databases (.cdb) found, keys of index_map
DynamicArenaAllocator index_names @private; // the keys

fn void init_index_lock() @init @private
{
	(void)index_lock.init();
}

<* Indexes the files in the archives of `dir` unless that's done already. Holds index_lock. *>
fn void build_index(String dir) @private
{
	if (index_dir == dir) return;
	clear_index();
	index_dir = dir.copy(mem);
	index_archives.init(mem);
	index_map.init(mem);
	index_dbs.init(mem);
	index_names.init(mem, 1024 * 1024);
	@pool()
	{
		List{detection::ArchiveRef} refs;
		refs.init(tmem);
		detection::list_archives(tmem, dir, &refs);
		foreach (r : refs)
		{
			Archive*? a = formats::open(r.path);
			if (catch a) continue;
			defer a.close();
			uint ai = (uint)index_archives.len();
			bool listed;
			for (sz i = 0; i < a.len(); i++)
			{
				String p = a.entries[i].path;
				if (!indexed(p)) continue;
				if (!listed)
				{
					index_archives.push(r.path.copy(mem));
					listed = true;
				}
				String key = p.copy(&index_names);
				if (key.ends_with(".cdb") && !index_map.has_key(key)) index_dbs.push(key);
				index_map.set(key, { ai, (uint)i });
			}
		}
	};
}

<* Frees the index of files and the material databases (they are made again when needed). *>
fn void forget_texture_index()
{
	{
		index_lock.lock();
		defer index_lock.unlock();
		clear_index();
	}
	material_lock.lock();
	defer material_lock.unlock();
	clear_material_dbs();
}

<* Holds index_lock. *>
fn void clear_index() @private
{
	if (!index_dir.len) return;
	free(index_dir.ptr);
	foreach (a : index_archives) free(a.ptr);
	index_archives.free();
	index_map.free();
	index_dbs.free();
	index_names.free();
	index_dir = "";
	index_archives = {};
	index_map = {};
	index_dbs = {};
	index_names = {};
}

// ---------------------------------------------------------------- the material databases of a Data folder

Mutex material_lock @private;
String material_dir @private;              // the folder read ("" none)
bool material_all_slots @private;
List{MaterialDb} material_dbs @private;    // the creations' first, the game's own last

fn void init_material_lock() @init @private
{
	(void)material_lock.init();
}

<* Reads the .cdb files of `dir`, unless done already (with every texture slot when `all_slots`). Holds material_lock. *>
fn void load_material_dbs(String dir, bool all_slots) @private
{
	dir = archive_dir(dir);
	if (material_dir == dir && (material_all_slots || !all_slots)) return;
	clear_material_dbs();
	material_dir = dir.copy(mem);
	material_all_slots = all_slots;
	material_dbs.init(mem);
	List{String} keys;
	keys.init(mem);
	defer
	{
		foreach (k : keys) free(k.ptr);
		keys.free();
	}
	{
		index_lock.lock();
		defer index_lock.unlock();
		build_index(dir);
		foreach (k : index_dbs) keys.push(k.copy(mem));
	}
	// creations (materials\creations\…) before the game's own database
	quicksort(keys.array_view(), fn int(String a, String b) => a.starts_with("materials\\creations\\") == b.starts_with("materials\\creations\\") ? detection::compare_names(a, b) : (a.starts_with("materials\\creations\\") ? -1 : 1));
	foreach (k : keys)
	{
		@pool()
		{
			char[]? data = find_file(k, dir, null);
			if (catch data) continue;
			MaterialDb? db = load_material_db(data, mem, all_slots);
			if (catch err = db) continue;
			material_dbs.push(db);
		};
	}
}

<* Holds material_lock. *>
fn void clear_material_dbs() @private
{
	if (!material_dir.len) return;
	free(material_dir.ptr);
	foreach (&db : material_dbs) db.free();
	material_dbs.free();
	material_dir = "";
	material_dbs = {};
}
