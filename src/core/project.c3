<*
 Project manifests (.bamproj): a work-in-progress archive build.

   # Bethesda Archive Manager project
   [project]
   version=1
   name=MyMod
   target=SKYRIM_SE
   compress=1
   level=6
   retain_strings=1
   embed_names=0
   align_blocks=0
   split_textures=1
   auto_flags=1
   source=C:\Mods\MyMod
   output=C:\Mods\MyMod.bsa
   [files]
   +meshes\armor\iron.nif
   -textures\armor\unused.dds
   +textures\armor\iron_x.dds
   [tags]
   normal textures\armor\iron_x.dds
   [folders]
   textures\new

 A '+' file is included in the build, a '-' file is staged but excluded.
 File paths are relative to `source`, written with the case the names have
 on disk (the archive path is that in lower case; Linux minds the case of
 file names), unless a file was added from
 elsewhere (dropped from the file manager): then its own location follows
 a '|' ("+textures\new.dds|D:\Work\new.dds").
 [tags] lists the textures tagged by hand: the TexTag key, a space, the path.
 [folders] lists the folders made in the app, which show even while empty
 (an archive has no empty folders: they are left out of the build).
*>
module bam::core::project;
import std::io, std::io::file, std::io::path, std::sort, std::collections::list, std::core::mem::allocators;
import bam::formats, bam::textures, bam::platform;

excuse BAD_PROJECT;

const String EXTENSION = "bamproj";

struct StagedFile
{
	String path;     // inside the archive, archive style
	long size;
	bool included;
	String origin;   // where the file is on disk when it is not source\path
	TexTag tag;      // textures: what it is, set by hand (AUTO: from its name)
	String disk;     // `path` under `source` with the case it has on disk, when that isn't all lower case
}

<* Where the bytes of a staged file are read from. *>
fn String Project.location(&self, StagedFile* f, Allocator allocator)
{
	if (f.origin.len) return f.origin.copy(allocator);
	return formats::path_join(allocator, self.source, f.disk.len ? f.disk : f.path);
}

struct Project
{
	String name;
	String file_path;   // where the project was saved / loaded
	String source;
	String output;
	BuildOptions options;
	List{StagedFile} files;
	List{String} folders;   // folders made in the app ("textures\new"); they show even while empty
	bool dirty;
	DynamicArenaAllocator strings;
}

fn void Project.init(&self)
{
	*self = {};
	self.strings.init(mem, 16 * 1024);
	self.files.init(mem);
	self.folders.init(mem);
	self.name = "Untitled";
	// as Cathedral Assets Optimizer packs a mod (formats/split.c3): textures in their own archive
	self.options = { .target = SKYRIM_SE, .compress = true, .level = 6, .retain_strings = true, .split_textures = true, .auto_flags = true };
}

fn void Project.free(&self)
{
	self.files.free();
	self.folders.free();
	self.strings.free();
}

fn void Project.reset(&self)
{
	self.free();
	self.init();
}

fn String Project.keep(&self, String s) => s.copy(&self.strings);

<* `on_disk` (\ separated, kept) when it isn't just the archive path `rel`, else "". *>
fn String Project.disk_name(&self, String rel, String on_disk)
{
	if (on_disk.len != rel.len) return self.keep(on_disk.treplace("/", "\\"));
	foreach (i, c : on_disk)
	{
		if (c == rel[i] || (c == '/' && rel[i] == '\\')) continue;
		return self.keep(on_disk.treplace("/", "\\"));
	}
	return "";
}

fn sz Project.included_count(&self)
{
	sz n = 0;
	foreach (&f : self.files) if (f.included) n++;
	return n;
}

fn long Project.included_size(&self)
{
	long total = 0;
	foreach (&f : self.files) if (f.included) total += f.size;
	return total;
}

<*
 Stages every file below `folder` (recursively). The folder becomes the
 archive root: "folder/meshes/a.nif" is stored as "meshes\a.nif".
*>
fn void? Project.stage_folder(&self, String folder)
{
	self.files.clear();
	self.folders.clear();
	self.source = self.keep(folder);
	if (self.name == "Untitled") self.name = self.keep(path::tnew(folder)!.basename());
	@pool()
	{
		PathList entries = path::ls(tmem, path::tnew(folder)!, no_dirs: true, recursive: true)!;
		foreach (p : entries)
		{
			String rel = formats::normalize_path(tmem, (String)p);
			String full = formats::path_join(tmem, folder, (String)p);
			// plugins, archives, readmes, sources … stay loose (dimmed: Space packs one anyway)
			bool wanted = formats::role_of(self.options.target, rel) != LEFT_OUT;
			if (self.options.target.is_texture() && !self.options.split_textures) wanted = wanted && rel.ends_with(".dds");
			self.files.push({ self.keep(rel), file::get_size(full) ?? 0, wanted, "", AUTO, self.disk_name(rel, (String)p) });
		}
	};
	quicksort(self.files.array_view(), fn int(StagedFile a, StagedFile b) => compare(a.path, b.path));
	self.dirty = true;
}

<*
 Adds files and folders dropped from the file manager under the archive
 folder `into` ("" for the root, else "textures\armor"). A folder keeps
 its name and its tree; a file already staged at the same place is replaced.
 Returns the number of files added.
*>
fn sz? Project.add_paths(&self, String[] paths, String into)
{
	sz added = 0;
	@pool()
	{
		foreach (p : paths)
		{
			String name = formats::normalize_path(tmem, path::tnew(p)!.basename());
			String base = into.len ? string::tformat("%s\\%s", into, name) : name;
			if (file::is_dir(p))
			{
				PathList entries = path::ls(tmem, path::tnew(p)!, no_dirs: true, recursive: true)!;
				foreach (e : entries)
				{
					String rel = string::tformat("%s\\%s", base, formats::normalize_path(tmem, (String)e));
					self.put(rel, formats::path_join(tmem, p, (String)e));
					added++;
				}
			}
			else
			{
				self.put(base, p);
				added++;
			}
		}
	};
	quicksort(self.files.array_view(), fn int(StagedFile a, StagedFile b) => compare(a.path, b.path));
	if (self.name == "Untitled" && paths.len == 1 && file::is_dir(paths[0])) self.name = self.keep(path::tnew(paths[0])!!.basename());
	self.dirty = true;
	return added;
}

fn void Project.put(&self, String rel, String origin)
{
	String normalized = formats::normalize_path(tmem, rel);
	bool wanted = !self.options.target.is_texture() || self.options.split_textures || normalized.ends_with(".dds");
	StagedFile f = { self.keep(normalized), file::get_size(origin) ?? 0, wanted, self.keep(origin), AUTO, "" };
	foreach (&old : self.files)
	{
		if (old.path == f.path)
		{
			f.tag = old.tag;
			*old = f;
			return;
		}
	}
	self.files.push(f);
}

<* Takes the files at `indices` (any order) out of the project. The files on disk are not touched. *>
fn void Project.remove(&self, sz[] indices)
{
	if (!indices.len) return;
	@pool()
	{
		bool[] gone = mem::talloc_array(bool, self.files.len());
		foreach (&g : gone) *g = false;
		foreach (i : indices) if (i < gone.len) gone[i] = true;
		List{StagedFile} kept;
		kept.init(mem);
		foreach (i, &f : self.files) if (!gone[i]) kept.push(*f);
		self.files.free();
		self.files = kept;
	};
	self.dirty = true;
}

excuse BAD_NAME;      // empty, "." / "..", or holding \ / : * ? " < > |
excuse NAME_TAKEN;    // another file or folder already has the new name

fn bool valid_name(String n) @private
{
	if (!n.len || n == "." || n == "..") return false;
	foreach (c : n)
	{
		switch (c)
		{
			case '\\': case '/': case ':': case '*': case '?': case '"': case '<': case '>': case '|':
				return false;
			default:
				if (c < 32) return false;
		}
	}
	return true;
}

<* True when a file or a made folder is at `p` or below it. *>
fn bool Project.has_path(&self, String p) @private
{
	@pool()
	{
		String below = string::tformat("%s\\", p);
		foreach (&f : self.files) if (f.path == p || f.path.starts_with(below)) return true;
		foreach (d : self.folders) if (d == p || d.starts_with(below)) return true;
	};
	return false;
}

<*
 Makes the empty folder `name` in the folder `parent` ("" for the root).
 Returns its path.
*>
fn String? Project.add_folder(&self, String parent, String name)
{
	String n = name.trim();
	if (!valid_name(n)) return BAD_NAME~;
	@pool()
	{
		String fresh = formats::normalize_path(tmem, parent.len ? string::tformat("%s\\%s", parent, n) : n);
		if (self.has_path(fresh)) return NAME_TAKEN~;
		String kept = self.keep(fresh);
		self.folders.push(kept);
		self.dirty = true;
		return kept;
	};
}

<* Forgets the made folders at `p` and below it (Delete on a folder). Returns how many. *>
fn sz Project.remove_folder(&self, String p)
{
	sz removed = 0;
	@pool()
	{
		String below = string::tformat("%s\\", p);
		for (sz i = self.folders.len(); i > 0; i--)
		{
			String d = self.folders[i - 1];
			if (d != p && !d.starts_with(below)) continue;
			self.folders.remove_at(i - 1);
			removed++;
		}
	};
	if (removed) self.dirty = true;
	return removed;
}

<*
 Renames the file or folder at `old` ("textures\armor") to `name`, its new
 last part. The files and made folders below a folder move with it. The
 files on disk keep their names: a moved file remembers where its bytes are.
 Returns how many files moved; `changed` is false when the name stayed the same.
*>
fn sz? Project.rename(&self, String old, String name, bool folder, bool* changed = null)
{
	if (changed) *changed = false;
	String n = name.trim();
	if (!valid_name(n)) return BAD_NAME~;
	@pool()
	{
		String parent = formats::split_dir(old)[0];
		String fresh = formats::normalize_path(tmem, parent.len ? string::tformat("%s\\%s", parent, n) : n);
		if (fresh == old) return 0;
		String old_below = string::tformat("%s\\", old);
		String fresh_below = string::tformat("%s\\", fresh);
		foreach (&f : self.files)
		{
			bool moves = folder ? f.path.starts_with(old_below) : f.path == old;
			if (!moves && (f.path == fresh || f.path.starts_with(fresh_below))) return NAME_TAKEN~;
		}
		foreach (d : self.folders)
		{
			bool moves = folder && (d == old || d.starts_with(old_below));
			if (!moves && (d == fresh || d.starts_with(fresh_below))) return NAME_TAKEN~;
		}
		sz moved = 0;
		foreach (&f : self.files)
		{
			String rest;
			if (folder)
			{
				if (!f.path.starts_with(old_below)) continue;
				rest = f.path[old.len..];   // "\iron.dds"
			}
			else
			{
				if (f.path != old) continue;
				rest = "";
			}
			if (!f.origin.len) f.origin = self.keep(self.location(f, tmem));
			f.path = self.keep(string::tformat("%s%s", fresh, rest));
			moved++;
		}
		if (folder)
		{
			foreach (&d : self.folders)
			{
				if (*d != old && !d.starts_with(old_below)) continue;
				*d = self.keep(string::tformat("%s%s", fresh, (*d)[old.len..]));
			}
		}
		quicksort(self.files.array_view(), fn int(StagedFile a, StagedFile b) => compare(a.path, b.path));
		self.dirty = true;
		if (changed) *changed = true;
		return moved;
	};
}

excuse MOVE_INTO_ITSELF;   // a folder dropped on itself or on a folder inside it

<*
 Moves the files and folders at `items` (`folders[i]` tells which are
 folders) into the folder `into` ("" for the root), keeping their names:
 a drag inside the project tree. Only the paths inside the archive change;
 the files on disk stay where they are, each moved file remembering where
 its bytes are, as rename does. An item already in `into`, or inside
 another moved folder, stays put. Nothing moves when a name is already
 taken in `into` (NAME_TAKEN, as rename) or when a folder would go into
 itself (MOVE_INTO_ITSELF). Returns how many files moved.
*>
fn sz? Project.move(&self, String[] items, bool[] folders, String into)
{
	@pool()
	{
		String dest = formats::normalize_path(tmem, into);
		List{String} olds;
		olds.init(tmem);
		List{String} freshes;
		freshes.init(tmem);
		List{bool} is_folder;
		is_folder.init(tmem);
		foreach (i, item : items)
		{
			bool folder = folders[i];
			if (folder && (dest == item || dest.starts_with(string::tformat("%s\\", item)))) return MOVE_INTO_ITSELF~;
		}
		foreach (i, item : items)
		{
			bool folder = folders[i];
			if (formats::split_dir(item)[0] == dest) continue;   // already there
			bool nested = false;
			foreach (j, other : items)
			{
				if (j != i && folders[j] && item.starts_with(string::tformat("%s\\", other))) nested = true;
			}
			if (nested) continue;
			String name = formats::split_dir(item)[1];
			String fresh = dest.len ? string::tformat("%s\\%s", dest, name) : name;
			foreach (f : freshes) if (f == fresh) return NAME_TAKEN~;   // two moved items with one name
			olds.push(item);
			freshes.push(fresh);
			is_folder.push(folder);
		}
		if (!olds.len()) return 0;

		String[] o = olds.array_view();
		bool[] of = is_folder.array_view();
		foreach (k, fresh : freshes)
		{
			String below = string::tformat("%s\\", fresh);
			foreach (&f : self.files)
			{
				if (owner(o, of, f.path) < 0 && (f.path == fresh || f.path.starts_with(below))) return NAME_TAKEN~;
			}
			foreach (d : self.folders)
			{
				if (owner(o, of, d) < 0 && (d == fresh || d.starts_with(below))) return NAME_TAKEN~;
			}
		}

		sz moved = 0;
		foreach (&f : self.files)
		{
			sz k = owner(o, of, f.path);
			if (k < 0) continue;
			if (!f.origin.len) f.origin = self.keep(self.location(f, tmem));
			f.path = self.keep(string::tformat("%s%s", freshes[k], f.path[olds[k].len..]));
			moved++;
		}
		foreach (&d : self.folders)
		{
			sz k = owner(o, of, *d);
			if (k < 0) continue;
			*d = self.keep(string::tformat("%s%s", freshes[k], (*d)[olds[k].len..]));
		}
		quicksort(self.files.array_view(), fn int(StagedFile a, StagedFile b) => compare(a.path, b.path));
		self.dirty = true;
		return moved;
	};
}

<* The index of the moved item `p` is or is inside (-1: none). *>
fn sz owner(String[] olds, bool[] folders, String p) @private
{
	foreach (k, old : olds)
	{
		if (p == old) return k;
		if (folders[k] && p.len > old.len && p[old.len] == '\\' && p.starts_with(old)) return k;
	}
	return -1;
}

fn int compare(String a, String b) @private
{
	sz n = a.len < b.len ? a.len : b.len;
	for (sz i = 0; i < n; i++) if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
	return a.len < b.len ? -1 : (a.len > b.len ? 1 : 0);
}

fn String target_key(Target t) @private => t.description;

fn Target? target_from_key(String s) @private
{
	foreach (t : Target::values)
	{
		if (t.description == s) return t;
	}
	return BAD_PROJECT~;
}

fn void? Project.save(&self, String file_path)
{
	@pool()
	{
		DString s;
		s.tinit(4096);
		s.appendf("# Bethesda Archive Manager project\n[project]\nversion=1\n");
		s.appendf("name=%s\n", self.name);
		s.appendf("target=%s\n", target_key(self.options.target));
		s.appendf("compress=%d\n", self.options.compress ? 1 : 0);
		s.appendf("level=%d\n", self.options.level);
		s.appendf("retain_strings=%d\n", self.options.retain_strings ? 1 : 0);
		s.appendf("embed_names=%d\n", self.options.embed_names ? 1 : 0);
		s.appendf("align_blocks=%d\n", self.options.align_blocks ? 1 : 0);
		s.appendf("split_textures=%d\n", self.options.split_textures ? 1 : 0);
		s.appendf("auto_flags=%d\n", self.options.auto_flags ? 1 : 0);
		s.appendf("source=%s\n", self.source);
		s.appendf("output=%s\n", self.output);
		s.append("[files]\n");
		foreach (&f : self.files)
		{
			// a file moved or renamed in the app is read from `origin`: its line holds the new archive path
			s.appendf("%c%s", f.included ? '+' : '-', !f.origin.len && f.disk.len ? f.disk : f.path);
			if (f.origin.len) s.appendf("|%s", f.origin);
			s.append_char('\n');
		}
		bool tags = false;
		foreach (&f : self.files)
		{
			if (f.tag == AUTO) continue;
			if (!tags) s.append("[tags]\n");
			tags = true;
			s.appendf("%s %s\n", f.tag.key(), f.path);
		}
		if (self.folders.len())
		{
			s.append("[folders]\n");
			foreach (d : self.folders) s.appendf("%s\n", d);
		}
		file::save(file_path, s.str_view())!;
	};
	self.file_path = self.keep(file_path);
	self.dirty = false;
}

fn void? Project.load(&self, String file_path)
{
	char[] text = file::load(mem, file_path)!;
	defer free(text);
	self.reset();
	// projects saved before 1.2.3 made one archive with the flags set by hand: they still do
	self.options.split_textures = false;
	self.options.auto_flags = false;
	self.file_path = self.keep(file_path);
	bool in_files = false;
	bool in_tags = false;
	bool in_folders = false;
	// projects saved by 1.2.2 and older hold lower-case paths: on Linux, find the names as they are on disk
	NocaseLookup lookup;
	lookup.init();
	defer lookup.free();
	@pool()
	{
		foreach (raw : ((String)text).tsplit("\n"))
		{
			String line = raw.trim();
			if (!line.len || line[0] == '#') continue;
			if (line == "[project]" || line == "[files]" || line == "[tags]" || line == "[folders]")
			{
				in_files = line == "[files]";
				in_tags = line == "[tags]";
				in_folders = line == "[folders]";
				continue;
			}
			if (in_folders)
			{
				self.folders.push(self.keep(formats::normalize_path(tmem, line)));
				continue;
			}
			if (in_tags)
			{
				// an unknown tag or file is left out: the rest of the project still opens
				sz? space = line.index_of_char(' ');
				if (catch space) continue;
				TexTag? tag = textures::tag_from_key(line[:space]);
				if (catch tag) continue;
				String rel = formats::normalize_path(tmem, line[space + 1..]);
				foreach (&f : self.files)
				{
					if (f.path != rel) continue;
					f.tag = tag;
					break;
				}
				continue;
			}
			if (in_files)
			{
				if (line[0] != '+' && line[0] != '-') return BAD_PROJECT~;
				String rel = line[1..];
				String origin;
				sz? bar = rel.index_of_char('|');
				if (try bar)
				{
					origin = self.keep(rel[bar + 1..]);
					rel = rel[:bar];
				}
				String archived = formats::normalize_path(tmem, rel);
				StagedFile f = { self.keep(archived), 0, line[0] == '+', origin, AUTO, self.disk_name(archived, rel) };
				String at = self.location(&f, tmem);
				$if platform::CASE_SENSITIVE_FILES:
					if (!origin.len && !file::exists(at))
					{
						if (try found = lookup.find(tmem, self.source, rel))
						{
							f.disk = self.disk_name(archived, found);
							at = self.location(&f, tmem);
						}
					}
				$endif
				f.size = file::get_size(at) ?? 0;
				self.files.push(f);
				continue;
			}
			sz? eq = line.index_of_char('=');
			if (catch eq) return BAD_PROJECT~;
			String key = line[:eq];
			String value = line[eq + 1..];
			switch (key)
			{
				case "name": self.name = self.keep(value);
				case "target": self.options.target = target_from_key(value)!;
				case "compress": self.options.compress = value == "1";
				case "level": self.options.level = value.to_int() ?? 6;
				case "retain_strings": self.options.retain_strings = value == "1";
				case "embed_names": self.options.embed_names = value == "1";
				case "align_blocks": self.options.align_blocks = value == "1";
				case "split_textures": self.options.split_textures = value == "1";
				case "auto_flags": self.options.auto_flags = value == "1";
				case "source": self.source = self.keep(value);
				case "output": self.output = self.keep(value);
				case "version": break;
				default: break;
			}
		}
	};
	self.dirty = false;
}
