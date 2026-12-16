<*
 Finding files whatever the case of their names.

 Archive paths are lower case ("textures\armor\iron.dds") and games are made
 on Windows, whose file systems don't mind case: a Data folder holds
 "Textures\Armor\Iron.dds" and the game still finds it. Linux file systems
 do mind (macOS's don't, by default), so there a path is looked for part by
 part, each part matched without regard to case.
*>
module bam::platform;
import std::io, std::io::file, std::io::path, std::os::env, std::collections::map, std::core::mem::allocators;

<* Whether this system's file systems tell "Data" from "data" (Linux). *>
const bool CASE_SENSITIVE_FILES = !env::WIN32 && !env::DARWIN;

<*
 The path of `rel` (/ or \ separated) under `dir`, with the case it really
 has on disk; NOT_FOUND when it isn't there. Where file names ignore case
 the path is only checked, not looked for.
*>
fn String? find_nocase(Allocator allocator, String dir, String rel)
{
	@pool()
	{
		String exact = join_path(tmem, dir, rel);
		if (file::exists(exact)) return exact.copy(allocator);
	};
	$if CASE_SENSITIVE_FILES:
		return find_nocase_walk(allocator, dir, rel);
	$else
		return io::FILE_NOT_FOUND~;
	$endif
}

<* find_nocase without the shortcut: every part of `rel` matched without regard to case (any system; tested). *>
fn String? find_nocase_walk(Allocator allocator, String dir, String rel)
{
	@pool()
	{
		String cur = dir;
		sz start = 0;
		for (sz i = 0; i <= rel.len; i++)
		{
			if (i < rel.len && rel[i] != '/' && rel[i] != '\\') continue;
			String part = rel[start:i - start];
			start = i + 1;
			if (!part.len || part == ".") continue;
			String exact = join_path(tmem, cur, part);
			if (file::exists(exact))
			{
				cur = exact;
				continue;
			}
			String? found = child_nocase(cur, part);
			if (catch found) return io::FILE_NOT_FOUND~;
			cur = join_path(tmem, cur, found);
		}
		return cur.copy(allocator);
	};
}

<*
 find_nocase for many paths under one folder: each folder is listed once and
 remembered, so a project of hundreds of thousands of files resolves quickly.
*>
struct NocaseLookup
{
	HashMap{String, String} names;   // "<dir>\x01<name>" (as on disk) and "<dir>\x00<name in lower case>" → the name on disk
	HashMap{String, bool} listed;    // folders read so far
	DynamicArenaAllocator arena;
}

fn void NocaseLookup.init(&self)
{
	self.names.init(mem);
	self.listed.init(mem);
	self.arena.init(mem, 64 * 1024);
}

fn void NocaseLookup.free(&self)
{
	self.names.free();
	self.listed.free();
	self.arena.free();
}

<*
 `rel` (/ or \ separated) under `dir`, with the case it really has on disk,
 relative to `dir` and \ separated; NOT_FOUND when it isn't there. A name
 that is there as written wins over one that differs only in case.
*>
fn String? NocaseLookup.find(&self, Allocator allocator, String dir, String rel)
{
	@pool()
	{
		DString found;
		found.tinit(rel.len + 1);
		String cur = dir;
		sz start = 0;
		for (sz i = 0; i <= rel.len; i++)
		{
			if (i < rel.len && rel[i] != '/' && rel[i] != '\\') continue;
			String part = rel[start:i - start];
			start = i + 1;
			if (!part.len || part == ".") continue;
			self.list(cur);
			String? name = self.names.get(string::tformat("%s\x01%s", cur, part));
			if (catch name) name = self.names.get(string::tformat("%s\x00%s", cur, lower(tmem, part)));
			if (catch name) return io::FILE_NOT_FOUND~;
			if (found.len()) found.append_char('\\');
			found.append(name);
			cur = join_path(&self.arena, cur, name);
		}
		return found.str_view().copy(allocator);
	};
}

fn void NocaseLookup.list(&self, String dir)
{
	if (self.listed.has_key(dir)) return;
	self.listed.set(dir.copy(&self.arena), true);
	@pool()
	{
		Path? where = path::tnew(dir);
		if (catch where) return;
		PathList? entries = path::ls(tmem, where);
		if (catch entries) return;
		foreach (p : entries)
		{
			String n = p.basename().copy(&self.arena);
			self.names.set(string::format(&self.arena, "%s\x01%s", dir, n), n);
			String folded = string::format(&self.arena, "%s\x00%s", dir, lower(tmem, n));
			if (!self.names.has_key(folded)) self.names.set(folded, n);
		}
	};
}

fn String lower(Allocator allocator, String s) @private
{
	char[] out = alloc::alloc_array(allocator, char, s.len);
	foreach (i, c : s) out[i] = c >= 'A' && c <= 'Z' ? c + 32 : c;
	return (String)out;
}

<* The name (tmem) of the entry of `dir` that is `name` but for case. *>
fn String? child_nocase(String dir, String name) @private
{
	Path where = path::tnew(dir)!;
	PathList entries = path::ls(tmem, where)!;
	foreach (p : entries)
	{
		String n = p.basename();
		if (n.len == name.len && equal_nocase(n, name)) return n;
	}
	return io::FILE_NOT_FOUND~;
}

fn bool equal_nocase(String a, String b) @private
{
	if (a.len != b.len) return false;
	foreach (i, c : a)
	{
		char x = c >= 'A' && c <= 'Z' ? c + 32 : c;
		char y = b[i] >= 'A' && b[i] <= 'Z' ? b[i] + 32 : b[i];
		if (x != y) return false;
	}
	return true;
}

<* `dir` and `rel` joined with this system's separator (also inside `rel`). *>
fn String join_path(Allocator allocator, String dir, String rel)
{
	while (rel.len && (rel[0] == '/' || rel[0] == '\\')) rel = rel[1..];
	bool sep = dir.len > 0 && dir[^1] != '/' && dir[^1] != '\\';
	char[] out = alloc::alloc_array(allocator, char, dir.len + (sep ? 1 : 0) + rel.len + 1);
	out[:dir.len] = dir[..];
	sz o = dir.len;
	if (sep) out[o++] = path::PREFERRED_SEPARATOR;
	foreach (c : rel) out[o++] = c == '/' || c == '\\' ? (char)path::PREFERRED_SEPARATOR : c;
	out[o] = 0;
	return (String)out[:o];
}

module bam::platform @feat(!WIN32);

extern fn CInt posix_access(ZString path, CInt mode) @cname("access") @private;

<* Whether files can be made in `dir`. *>
fn bool is_writable_dir(String dir) => @pool()
{
	return posix_access(dir.zstr_tcopy(), 2) == 0;   // W_OK
}

module bam::platform @feat(WIN32);

<* Windows: assumed (settings.toml has always gone beside the exe there). *>
fn bool is_writable_dir(String dir) => true;
