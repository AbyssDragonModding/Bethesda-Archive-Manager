<*
 How a project's files are spread over archives, the way Cathedral Assets
 Optimizer (CAO 7, through Guekka's bethutil "btu::bsa") packs a mod:

   - Skyrim SE, Fallout 4 and Starfield: textures (.dds below textures\ or
     interface\) go in their own archive, "<Plugin> - Textures.bsa" /
     "<Plugin> - Textures.ba2" (BA2: DX10), everything else in the main
     one, "<Plugin>.bsa" / "<Plugin> - Main.ba2" (BA2: GNRL). Older games
     load one archive per plugin: everything goes in "<Plugin>.bsa".
   - An archive holds at most 2000 MiB (BSA) or 4000 MiB (BA2). When the
     next file doesn't fit, the archive is closed and a numbered one
     started: "<Plugin>1.bsa", "<Plugin>1 - Textures.bsa",
     "<Plugin>1 - Main.ba2" … Each needs a plugin of its own name
     ("<Plugin>1.esp") for the game to load it.
   - Sounds, voices, lip files, compiled scripts, strings, Scaleform menus
     and other files the game streams or reads whole are stored, not
     compressed (btu's "incompressible" files).
   - Plugins, other archives, files at the root, and folders the game
     reads loose (SKSE, F4SE, MCM, FOMOD …) stay out.

 What is not copied from CAO: it measures an archive by its files'
 compressed size and fills archives largest file first; BAM measures the
 files as they are on disk (so an archive never goes over) and keeps
 them in path order, so a folder stays together. CAO writes dummy plugins
 for the numbered archives; BAM only names them.

 Only the plan is made here: which archive each file goes in, and its
 name. The archives themselves are written by Builder (builder.c3).
*>
module bam::formats;
import std::collections::list;

enum FileRole : char
{
	STANDARD,        // in the main archive, compressed
	TEXTURE,         // in the textures archive (when split)
	INCOMPRESSIBLE,  // in the main archive, stored as it is
	LEFT_OUT,        // never packed
}

fn String ext_of(String path) @private => split_ext(split_dir(path)[1])[1];

fn String top_folder(String path) @private
{
	if (try slash = path.index_of_char('\\')) return path[:slash];
	return "";   // a file at the root
}

fn bool is_one_of(String s, String[] list) @private
{
	foreach (x : list) if (s == x) return true;
	return false;
}

<* Extensions that are never packed: plugins and archives, and what only people or tools read. *>
const String[*] LEFT_OUT_EXTENSIONS = {
	".esp", ".esm", ".esl", ".bsa", ".ba2", ".bamproj",
	".json",   // SKSE / MCM settings, read loose (CAO packs no .json)
	".mp3",    // music the games stream from loose files (CAO packs no .mp3)
	".md", ".pdf", ".url", ".html", ".htm", ".log", ".rtf", ".doc", ".docx",
	".psd", ".xcf", ".kra", ".blend", ".blend1", ".max", ".spp", ".zip", ".7z", ".rar",
	".exe", ".dll", ".bat", ".bak", ".tmp",
};

<* The top folders that stay loose: script extenders, mod managers, MCM, sources. *>
const String[*] LEFT_OUT_FOLDERS = {
	"fomod", "skse", "f4se", "sfse", "obse", "nvse", "fose", "mcm", "edit scripts", "docs", "source",
	"calientetools", "nemesis_engine", "tools",
};

<*
 Stored as they are, never compressed (btu's incompressible lists, for
 every game together): sounds and voices, compiled scripts, strings,
 Scaleform menus, Havok caches, grass caches, shaders, LOD settings.
*>
const String[*] INCOMPRESSIBLE_EXTENSIONS = {
	".wav", ".xwm", ".fuz", ".ogg", ".lip", ".bik", ".wem",
	".pex", ".strings", ".dlstrings", ".ilstrings",
	".swf", ".gfx", ".seq", ".ini", ".txt", ".xml",
	".hkc", ".hkt", ".hkp", ".gid", ".lnk", ".lod", ".fxp",
	".vso", ".pso", ".vsh", ".psh", ".lsl", ".h", ".dat", ".ctl",
};

fn bool is_incompressible(String path) => is_one_of(ext_of(path), &INCOMPRESSIBLE_EXTENSIONS);

<* Games that load a textures archive next to the plugin's own (Morrowind finds archives by its .ini). *>
fn bool Target.can_split(self) => self == SKYRIM_SE || self.is_ba2();

<* What CAO does with the file at `path` (an archive path) for `t`. *>
fn FileRole role_of(Target t, String path)
{
	String ext = ext_of(path);
	String top = top_folder(path);
	// a file at the root isn't in a folder the game reads from archives
	if (!top.len || is_one_of(ext, &LEFT_OUT_EXTENSIONS) || is_one_of(top, &LEFT_OUT_FOLDERS)) return LEFT_OUT;
	if (t.can_split())
	{
		bool texture_folder = top == "textures" || top == "interface";
		if (texture_folder && ext == ".dds") return TEXTURE;
		// Skyrim SE's textures archive takes .png too; Fallout 4 and Starfield keep them in Main
		if (top == "textures" && ext == ".png" && t == SKYRIM_SE) return TEXTURE;
	}
	if (is_one_of(ext, &INCOMPRESSIBLE_EXTENSIONS)) return INCOMPRESSIBLE;
	return STANDARD;
}

const ulong MEGABYTE = 1024 * 1024;

<* CAO's cap on an archive: 2000 MiB for a BSA, 4000 MiB for a BA2. *>
fn ulong max_archive_size(Target t) => (t.is_ba2() ? 4000ul : 2000ul) * MEGABYTE;

<* The BA2 kind for a target's textures / other files (BSA: the target itself). *>
fn Target Target.textures_part(self)
{
	switch (self)
	{
		case FO4_GENERAL: return FO4_TEXTURES;
		case FO4NG_GENERAL: return FO4NG_TEXTURES;
		case STARFIELD_GENERAL: return STARFIELD_TEXTURES;
		default: return self;
	}
}

fn Target Target.general_part(self)
{
	switch (self)
	{
		case FO4_TEXTURES: return FO4_GENERAL;
		case FO4NG_TEXTURES: return FO4NG_GENERAL;
		case STARFIELD_TEXTURES: return STARFIELD_GENERAL;
		default: return self;
	}
}

<*
 CAO's name for an archive of a set: "<base>.bsa", "<base> - Textures.bsa",
 "<base> - Main.ba2", "<base> - Textures.ba2", and from `index` 1 on the
 numbered ones that follow ("<base>1.bsa", "<base>1 - Textures.bsa" …).
*>
fn String archive_name(Allocator allocator, String base, Target t, bool textures, int index)
{
	@pool()
	{
		String number = index > 0 ? string::tformat("%d", index) : "";
		String suffix = textures ? " - Textures" : (t.is_ba2() ? " - Main" : "");
		return string::format(allocator, "%s%s%s.%s", base, number, suffix, t.extension());
	};
}

<* The plugin name a set is named after, from the file name chosen for its main archive. *>
fn String base_name(String file_name)
{
	String stem = split_ext(file_name)[0];
	foreach (String s : { " - Main", " - Textures" })
	{
		if (stem.len > s.len && stem.ends_with(s)) return stem[:stem.len - s.len];
	}
	return stem;
}

struct ArchivePlan
{
	Target target;
	bool textures;
	int index;          // 0 first, 1 the next one …
	ulong size;         // files' size before compression
	List{sz} files;     // indices into the paths given to plan_archives
}

fn void free_plans(List{ArchivePlan}* plans)
{
	foreach (&p : plans) p.files.free();
	plans.free();
}

<*
 Spreads `paths` (sizes `sizes`) over archives for `t`. With `split` (and a
 game that loads a textures archive), the textures get their own archives
 (for BA2: DX10). An archive takes files until the next one would take it
 over `limit` (0: no limit); a file bigger than the limit gets an archive of
 its own. Files keep their order. LEFT_OUT files are skipped when
 `skip_left_out` (a project packs them when the user included them).
*>
fn List{ArchivePlan} plan_archives(Allocator allocator, Target t, String[] paths, ulong[] sizes, bool split, ulong limit, bool skip_left_out = true)
{
	List{ArchivePlan} plans;
	plans.init(allocator);
	split = split && t.can_split();
	foreach (bool textures : { false, true })
	{
		if (textures && !split) break;
		Target target = split ? (textures ? t.textures_part() : t.general_part()) : t;
		sz current = -1;
		int count = 0;
		foreach (i, p : paths)
		{
			FileRole role = role_of(t, p);
			if (role == LEFT_OUT && skip_left_out) continue;
			if (split && (role == TEXTURE) != textures) continue;
			if (current < 0 || (limit && plans[current].size && plans[current].size + sizes[i] > limit))
			{
				ArchivePlan fresh = { .target = target, .textures = textures, .index = count++ };
				fresh.files.init(allocator);
				plans.push(fresh);
				current = plans.len() - 1;
			}
			plans[current].files.push(i);
			plans[current].size += sizes[i];
		}
	}
	return plans;
}

<*
 Where an archive of the set is written. `chosen` is the file the user
 picked; the others go beside it. With `cao_names`, every archive gets
 its CAO name from the plugin name in `chosen` ("MyMod - Main.ba2" →
 "MyMod - Textures.ba2"); without, the first archive is `chosen` itself
 and the ones after it are numbered ("MyMod1.bsa", "MyMod2.bsa" …).
*>
fn String plan_path(Allocator allocator, String chosen, ArchivePlan* plan, bool cao_names, bool first)
{
	if (!cao_names && first) return chosen.copy(allocator);
	sz cut = 0;
	for (sz i = chosen.len; i > 0; i--)
	{
		if (chosen[i - 1] == '/' || chosen[i - 1] == '\\')
		{
			cut = i;
			break;
		}
	}
	String dir = chosen[:cut];
	String file = chosen[cut..];
	@pool()
	{
		String name;
		if (cao_names)
		{
			name = archive_name(tmem, base_name(file), plan.target, plan.textures, plan.index);
		}
		else
		{
			name = string::tformat("%s%d.%s", split_ext(file)[0], plan.index, plan.target.extension());
		}
		return string::format(allocator, "%s%s", dir, name);
	};
}
