<*
 The update logic of the launcher (launcher/), without the network and the
 window: versions, the release the GitHub API describes, checking a download,
 and installing a release zip over the installed files with a backup that is
 put back if anything fails. Kept in src/ so the tests cover it.

 Each system has its own zip (asset_name): windows-x64 and linux-x64 hold the
 files flat; the macos one holds the app bundle, whose Contents/MacOS folder is
 the install folder (ZIP_PREFIX): the files outside it (Info.plist, the icon)
 are left as they are by an update.

 The install folder holds (beside the files of the zip):
   version.txt   the installed release tag (v1.1.2), written by the release
                 workflow and rewritten after each update. A build without it
                 (a developer build) is never updated.
   launcher.ini  the launcher's settings.
   settings.toml the app's settings (src/core/settings.c3).
   .update\      staging and backup folders while an update runs; removed by
                 the next start of the launcher (a running exe or a loaded DLL
                 moved there can only be deleted once its process has ended).
*>
module bam::update;
import std::io, std::io::file, std::io::path, std::collections::list, std::collections::object;
import std::encoding::json, std::hash::sha256, std::compression::zip, std::os::env;
import libc;

const String REPO = "AbyssDragonModding/Bethesda-Archive-Manager";
const String LATEST_RELEASE_URL = "https://api.github.com/repos/" +++ REPO +++ "/releases/latest";
const String APP_EXE = env::WIN32 ? "Bethesda-Archive-Manager.exe" : "Bethesda-Archive-Manager";
const String LAUNCHER_EXE = env::WIN32 ? "Bethesda-Archive-Manager-Launcher.exe" : "Bethesda-Archive-Manager-Launcher";
<* The Raven UI library, by the name the exes look for at run time. *>
const String RAVEN_LIB = env::WIN32 ? "raven.dll" : env::DARWIN ? "libraven.0.dylib" : "libraven.so.0";
<* The system part of the release zips' names (the macOS build runs on Apple silicon and Intel Macs). *>
const String PLATFORM = env::WIN32 ? "windows-x64" : env::DARWIN ? "macos" : "linux-x64";
<* Where the installed files are inside this system's zip. *>
const String ZIP_PREFIX = env::DARWIN ? "Bethesda Archive Manager.app/Contents/MacOS/" : "";
const String VERSION_FILE = "version.txt";
const String SETTINGS_FILE = "launcher.ini";
const String APP_SETTINGS_FILE = "settings.toml";
const String WORK_DIR = ".update";
<* Files a release zip must hold to be installed (the launcher is optional: releases before it had none). *>
const String[] REQUIRED_FILES = { APP_EXE, RAVEN_LIB };

faultdef BAD_VERSION, BAD_RELEASE, NO_ASSET, SIZE_MISMATCH, CHECKSUM_MISMATCH, INCOMPLETE_RELEASE, MOVE_FAILED;

// ---------------------------------------------------------------- versions

struct Version
{
	int major, minor, patch;
}

<* "v1.2.3", "1.2" or "V1.2.3-beta" (the suffix is ignored). *>
fn Version? parse_version(String text)
{
	String s = text.trim();
	if (s.len > 0 && (s[0] == 'v' || s[0] == 'V')) s = s[1..];
	foreach (i, c : s)
	{
		if (c == '-' || c == '+' || c == ' ')
		{
			s = s[:i];
			break;
		}
	}
	if (s.len == 0) return BAD_VERSION~;
	int[3] parts;
	int part = 0;
	bool digit = false;
	foreach (c : s)
	{
		if (c == '.')
		{
			if (!digit || part == 2) return BAD_VERSION~;
			part++;
			digit = false;
			continue;
		}
		if (c < '0' || c > '9') return BAD_VERSION~;
		if (parts[part] > 100_000) return BAD_VERSION~;
		parts[part] = parts[part] * 10 + (c - '0');
		digit = true;
	}
	if (!digit) return BAD_VERSION~;
	return { parts[0], parts[1], parts[2] };
}

fn int Version.compare(self, Version other)
{
	if (self.major != other.major) return self.major < other.major ? -1 : 1;
	if (self.minor != other.minor) return self.minor < other.minor ? -1 : 1;
	if (self.patch != other.patch) return self.patch < other.patch ? -1 : 1;
	return 0;
}

<* Whether `latest` is a newer version than `installed`; false when either can't be read. *>
fn bool is_newer(String latest, String installed)
{
	Version? a = parse_version(latest);
	Version? b = parse_version(installed);
	if (catch a) return false;
	if (catch b) return false;
	return a.compare(b) > 0;
}

// ---------------------------------------------------------------- the release

<* The zip the release workflow publishes for a tag and a system (PLATFORM: this one). *>
fn String asset_name(Allocator allocator, String tag, String platform = PLATFORM) => string::format(allocator, "Bethesda-Archive-Manager-%s-%s.zip", tag, platform);

struct Release
{
	String tag;
	String page_url;    // the release's page on GitHub
	String asset;       // file name of the zip
	String url;         // where to download it
	long size;
	String sha256;      // lowercase hex, "" when the API gave none
}

fn void Release.free(&self, Allocator allocator)
{
	alloc::free(allocator, self.tag.ptr);
	alloc::free(allocator, self.page_url.ptr);
	alloc::free(allocator, self.asset.ptr);
	alloc::free(allocator, self.url.ptr);
	alloc::free(allocator, self.sha256.ptr);
	*self = {};
}

<*
 Reads the answer of GET /repos/{owner}/{repo}/releases/latest: the tag, and
 the zip asset for that tag with its size and SHA-256 (GitHub gives a
 "digest": "sha256:..." for every asset).
*>
fn Release? parse_release(Allocator allocator, String json_text, String platform = PLATFORM) => @pool()
{
	Object* root = json_text.tparse_json(JSON)!;
	if (!root.is_map()) return BAD_RELEASE~;
	String tag = root.get_string("tag_name") ?? BAD_RELEASE~!;
	if (catch parse_version(tag)) return BAD_RELEASE~;
	String page = root.get_string("html_url") ?? "";
	String wanted = asset_name(tmem, tag, platform);
	Object* assets = root.get("assets") ?? BAD_RELEASE~!;
	if (!assets.is_array()) return BAD_RELEASE~;
	for (sz i = 0; i < assets.get_len(); i++)
	{
		Object* a = assets.get_at(i);
		if (!a.is_map()) continue;
		String name = a.get_string("name") ?? "";
		if (name != wanted) continue;
		String url = a.get_string("browser_download_url") ?? BAD_RELEASE~!;
		long size = a.get_long("size") ?? BAD_RELEASE~!;
		String digest = a.get_string("digest") ?? "";
		String hex = "";
		if (digest.starts_with("sha256:"))
		{
			hex = digest[7..].to_lower_tcopy();
			if (hex.len != 64) return BAD_RELEASE~;
		}
		return {
			.tag = tag.copy(allocator),
			.page_url = page.copy(allocator),
			.asset = name.copy(allocator),
			.url = url.copy(allocator),
			.size = size,
			.sha256 = hex.copy(allocator),
		};
	}
	return NO_ASSET~;
}

// ---------------------------------------------------------------- checking a download

fn String? sha256_file_hex(Allocator allocator, String file_path)
{
	File f = file::open(file_path, "rb")!;
	defer (void)f.close();
	Sha256 h;
	h.init();
	char[] buf = mem::alloc_array(char, 1 << 20);
	defer free(buf);
	while (true)
	{
		sz n = f.read(buf)!;
		if (n == 0) break;
		h.update(buf[:n]);
	}
	char[sha256::HASH_SIZE] digest = h.final();
	char[64] hex;
	foreach (i, b : digest)
	{
		hex[i * 2] = "0123456789abcdef"[b >> 4];
		hex[i * 2 + 1] = "0123456789abcdef"[b & 15];
	}
	return ((String)hex[..]).copy(allocator);
}

<* The download has the size the release gives and, when it gives one, its SHA-256. *>
fn void? verify_download(String file_path, long size, String sha256_hex)
{
	long actual = file::get_size(file_path)!;
	if (actual != size) return SIZE_MISMATCH~;
	if (sha256_hex.len == 0) return;
	@pool()
	{
		String got = sha256_file_hex(tmem, file_path)!;
		if (got != sha256_hex) return CHECKSUM_MISMATCH~;
	};
}

// ---------------------------------------------------------------- installed version and settings

<* The tag in version.txt, or an error when there is none (a developer build). *>
fn String? read_installed_version(Allocator allocator, String dir) => @pool()
{
	String p = path::tnew(dir)!.tappend(VERSION_FILE)!;
	char[] data = file::load_temp(p)!;
	String tag = ((String)data).trim();
	if (catch parse_version(tag)) return BAD_VERSION~;
	return tag.copy(allocator);
}

fn void? write_installed_version(String dir, String tag) => @pool()
{
	String p = path::tnew(dir)!.tappend(VERSION_FILE)!;
	file::save(p, string::tformat("%s\n", tag))!;
}

struct Settings
{
	bool check_for_updates;
}

<* launcher.ini: `check_for_updates=true|false`. Missing or unreadable: the defaults. *>
fn Settings load_settings(String dir) => @pool()
{
	Settings s = { .check_for_updates = true };
	Path? p = path::tnew(dir).tappend(SETTINGS_FILE);
	if (catch p) return s;
	char[]? data = file::load_temp(p);
	if (catch data) return s;
	foreach (line : ((String)data).tsplit("\n"))
	{
		sz? eq = line.index_of_char('=');
		if (catch eq) continue;
		String key = line[:eq].trim();
		String value = line[eq + 1..].trim();
		switch (key)
		{
			case "check_for_updates": s.check_for_updates = value != "false" && value != "0";
		}
	}
	return s;
}

fn void? save_settings(String dir, Settings* s) => @pool()
{
	String p = path::tnew(dir)!.tappend(SETTINGS_FILE)!;
	String text = string::tformat("# Bethesda Archive Manager launcher\ncheck_for_updates=%s\n",
		s.check_for_updates ? "true" : "false");
	file::save(p, text)!;
}

// ---------------------------------------------------------------- installing

<* Renames a file, also a running exe or a loaded DLL (Windows allows that, not deleting them; Linux and macOS allow both). *>
fn void? move_file(String from, String to) => @pool()
{
	$if env::WIN32:
		WString f = from.to_temp_wstring()!;
		WString t = to.to_temp_wstring()!;
		if (!move_file_ex_w(f, t, MOVEFILE_WRITE_THROUGH)) return MOVE_FAILED~;
	$else
		if (libc::rename(from.zstr_tcopy(), to.zstr_tcopy()) != 0) return MOVE_FAILED~;
	$endif
}

extern fn CInt move_file_ex_w(WString from, WString to, uint flags) @cname("MoveFileExW");
const uint MOVEFILE_WRITE_THROUGH = 0x8;

<* Removes what an earlier update left in .update (its files are no longer in use by then). *>
fn void cleanup(String dir) => @pool()
{
	Path? work = path::tnew(dir).tappend(WORK_DIR);
	if (catch work) return;
	if (path::is_dir(work)) (void)path::rmtree(work);
}

struct Placed
{
	String name;
	bool had_old;
}

<*
 Installs a release zip into `dir`, then writes `tag` to version.txt.

 The zip is unpacked to .update\staging (the stdlib's reader checks every
 file's CRC and refuses paths outside the folder) and must hold the app's exe
 and the Raven library. Only the files under `prefix` are installed, by their
 path below it (macOS: the app bundle's Contents/MacOS). Then, file by file, the installed file is moved to
 .update\backup and the new one moved in: renames on one volume, which also
 work for the running launcher and its raven.dll. If any step fails, the new
 files are removed and the backups moved back, so the old version is left as
 it was.
*>
fn void? install(String zip_path, String dir, String tag, String prefix = ZIP_PREFIX) => @pool()
{
	Path root = path::tnew(dir)!;
	Path work = root.tappend(WORK_DIR)!;
	// A leftover from an earlier run (cleanup at start could not remove a file
	// that was still in use): give this run folders of its own.
	Path staging = work.tappend("staging")!;
	Path backup = work.tappend("backup")!;
	for (int n = 2; path::exists(staging) || path::exists(backup); n++)
	{
		staging = work.tappend(string::tformat("staging-%d", n))!;
		backup = work.tappend(string::tformat("backup-%d", n))!;
	}
	path::mkdir(staging, true)!;
	defer (void)path::rmtree(staging);

	List{String} names;
	names.init(tmem);
	{
		ZipArchive z = zip::open(tmem, zip_path)!;
		defer (void)z.close();
		z.extract(staging)!;
		for (sz i = 0; i < z.count(); i++)
		{
			ZipEntry e = z.stat_at(i)!;
			if (e.is_directory) continue;
			String name = e.name.tcopy();
			foreach (&c : name) if (*c == '\\') *c = '/';
			if (prefix.len)
			{
				if (!name.starts_with(prefix)) continue;
				name = name[prefix.len..];
				if (!name.len) continue;
			}
			// files the launcher owns, never taken from a zip
			if (name == WORK_DIR || name.starts_with(WORK_DIR +++ "/") || name == SETTINGS_FILE || name == APP_SETTINGS_FILE) continue;
			names.push(name);
		}
	}
	foreach (req : REQUIRED_FILES)
	{
		bool found;
		foreach (n : names) if (n == req) found = true;
		if (!found) return INCOMPLETE_RELEASE~;
	}

	List{Placed} placed;
	placed.init(tmem);
	defer catch
	{
		// put everything back as it was, newest first
		for (sz i = placed.len(); i > 0; i--)
		{
			Placed p = placed[i - 1];
			String target = root.tappend(p.name)!!;
			(void)file::delete(target);
			if (p.had_old) (void)move_file(backup.tappend(p.name)!!, target);
		}
	}
	foreach (name : names)
	{
		Path target = root.tappend(name)!;
		Path from = staging.tappend(prefix)!.tappend(name)!;
		if (try parent = target.parent()) (void)path::mkdir(parent, true);
		bool had_old = path::is_file(target);
		if (had_old)
		{
			Path saved = backup.tappend(name)!;
			if (try parent = saved.parent()) (void)path::mkdir(parent, true);
			move_file(target, saved)!;
			// from here on the rollback puts this file back
			placed.push({ name, true });
			move_file(from, target)!;
		}
		else
		{
			move_file(from, target)!;
			placed.push({ name, false });
		}
		// Linux, macOS: the zip reader doesn't keep file modes
		if (name == APP_EXE || name == LAUNCHER_EXE) make_executable(target);
	}
	write_installed_version(dir, tag)!;
	// the old files: what is still in use is removed by the next cleanup
	(void)path::rmtree(backup);
}

module bam::update @feat(!WIN32);

extern fn CInt posix_chmod(ZString path, uint mode) @cname("chmod") @private;

<* rwxr-xr-x, as the release zip has the exes. *>
fn void make_executable(String file_path) => @pool()
{
	(void)posix_chmod(file_path.zstr_tcopy(), 0o755);
}

module bam::update @feat(WIN32);

fn void make_executable(String file_path) {}
