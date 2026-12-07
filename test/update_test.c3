module bam_update_tests;
import std::io, std::io::file, std::io::path, std::compression::zip;
import bam::update;

fn void versions() @test
{
	update::Version v = update::parse_version("v1.12.3")!!;
	assert(v.major == 1 && v.minor == 12 && v.patch == 3);
	assert(update::parse_version(" 2.0 \n")!!.compare({ 2, 0, 0 }) == 0);
	assert(update::parse_version("V1.2.3-beta")!!.patch == 3);
	assert(@catch(update::parse_version("")));
	assert(@catch(update::parse_version("v")));
	assert(@catch(update::parse_version("1..2")));
	assert(@catch(update::parse_version("1.2.3.4")));
	assert(@catch(update::parse_version("dev-abc1234")));

	assert(update::is_newer("v1.1.2", "v1.1.1"));
	assert(update::is_newer("v1.10.0", "v1.9.9"), "numeric, not text order");
	assert(update::is_newer("v2.0.0", "1.99"));
	assert(!update::is_newer("v1.1.1", "v1.1.1"));
	assert(!update::is_newer("v1.1.0", "v1.1.1"));
	assert(!update::is_newer("v1.2.0", "dev"), "a build without a version is never updated");
	assert(!update::is_newer("garbage", "v1.0.0"));
}

const String RELEASE_JSON = `{
  "tag_name": "v1.1.2",
  "html_url": "https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/releases/tag/v1.1.2",
  "prerelease": false,
  "assets": [
    { "name": "Bethesda-Archive-Manager-v1.1.2-windows-x64.pdb", "size": 2052096,
      "browser_download_url": "https://example.invalid/x.pdb", "digest": "sha256:7d51b020235266c1733826ff61fc58be7d123f903fe7dec70de06804433a95b2" },
    { "name": "Bethesda-Archive-Manager-v1.1.2-windows-x64.zip", "size": 1417587,
      "browser_download_url": "https://example.invalid/x.zip", "digest": "sha256:463F08564BCE98FCA3A14A56194A57F69A5E5FF8ACFF96E84D4CED3602D6A0F1" }
  ]
}`;

fn void release_json() @test
{
	update::Release r = update::parse_release(mem, RELEASE_JSON)!!;
	defer r.free(mem);
	assert(r.tag == "v1.1.2");
	assert(r.asset == "Bethesda-Archive-Manager-v1.1.2-windows-x64.zip", "the zip, not the pdb");
	assert(r.url == "https://example.invalid/x.zip");
	assert(r.size == 1417587);
	assert(r.sha256 == "463f08564bce98fca3a14a56194a57f69a5e5ff8acff96e84d4ced3602d6a0f1", "lowercased");
	assert(r.page_url.ends_with("/v1.1.2"));

	assert(@catch(update::parse_release(mem, `{"tag_name": "v1.2.0", "assets": []}`)) == update::NO_ASSET);
	assert(@catch(update::parse_release(mem, `{"message": "API rate limit exceeded"}`)) == update::BAD_RELEASE);
	assert(@catch(update::parse_release(mem, `<html>`)));
	// no digest: still usable, checked by size only
	update::Release r2 = update::parse_release(mem, `{"tag_name": "v1.3.0", "assets": [{"name": "Bethesda-Archive-Manager-v1.3.0-windows-x64.zip", "size": 5, "browser_download_url": "u"}]}`)!!;
	defer r2.free(mem);
	assert(r2.sha256 == "" && r2.size == 5);
}

fn String test_dir(String name) => @pool()
{
	String dir = string::format(mem, "build/update_test/%s", name);
	Path p = path::tnew(dir)!!;
	if (path::exists(p)) path::rmtree(p)!!;
	path::mkdir(p, true)!!;
	return dir;
}

fn void make_zip(String zip_path, String[] names, String[] contents)
{
	ZipArchive z = zip::open(mem, zip_path, "w")!!;
	foreach (i, n : names) z.write_file(n, contents[i])!!;
	z.close()!!;
}

<* Temp memory: the callers run inside @pool. *>
fn String read(String dir, String name)
{
	return (String)file::load(tmem, path::tnew(dir)!!.tappend(name)!!)!!;
}

fn void put(String dir, String name, String text) => @pool()
{
	file::save(path::tnew(dir)!!.tappend(name)!!, text)!!;
}

fn void verify_download() @test => @pool()
{
	String dir = test_dir("verify");
	defer free(dir);
	String f = string::tformat("%s/abc.bin", dir);
	file::save(f, "abc")!!;
	String abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
	update::verify_download(f, 3, abc)!!;
	update::verify_download(f, 3, "")!!;
	assert(@catch(update::verify_download(f, 4, abc)) == update::SIZE_MISMATCH);
	assert(@catch(update::verify_download(f, 3, string::tformat("00%s", abc[2..]))) == update::CHECKSUM_MISMATCH);
}

fn void settings() @test => @pool()
{
	String dir = test_dir("settings");
	defer free(dir);
	update::Settings s = update::load_settings(dir);
	assert(s.check_for_updates, "on by default without a file");
	s.check_for_updates = false;
	update::save_settings(dir, &s)!!;
	update::Settings t = update::load_settings(dir);
	assert(!t.check_for_updates);
}

fn void install_replaces_files() @test => @pool()
{
	String dir = test_dir("install");
	defer free(dir);
	put(dir, "Bethesda-Archive-Manager.exe", "old exe");
	put(dir, "raven.dll", "old dll");
	put(dir, "launcher.ini", "check_for_updates=false\n");
	put(dir, "settings.toml", "theme = 'dark'\n");
	put(dir, "keep.txt", "the user's");
	update::write_installed_version(dir, "v1.0.0")!!;
	String zip_path = string::tformat("%s.zip", dir);
	make_zip(zip_path, { "Bethesda-Archive-Manager.exe", "raven.dll", "LICENSE", "docs/notes.txt", "launcher.ini", "settings.toml" },
		{ "new exe", "new dll", "license", "notes", "zip must not override settings", "nor the app's" });

	update::install(zip_path, dir, "v1.1.0")!!;
	assert(read(dir, "Bethesda-Archive-Manager.exe") == "new exe");
	assert(read(dir, "raven.dll") == "new dll");
	assert(read(dir, "LICENSE") == "license");
	assert(read(dir, "docs/notes.txt") == "notes");
	assert(read(dir, "keep.txt") == "the user's", "files not in the zip stay");
	assert(read(dir, "launcher.ini") == "check_for_updates=false\n", "settings are kept");
	assert(read(dir, "settings.toml") == "theme = 'dark'\n", "the app's settings too");
	assert(update::read_installed_version(tmem, dir)!! == "v1.1.0");
	update::cleanup(dir);
	assert(!path::exists(path::tnew(dir)!!.tappend(".update")!!));
}

fn void install_refuses_incomplete_zip() @test => @pool()
{
	String dir = test_dir("incomplete");
	defer free(dir);
	put(dir, "Bethesda-Archive-Manager.exe", "old exe");
	update::write_installed_version(dir, "v1.0.0")!!;
	String zip_path = string::tformat("%s.zip", dir);
	make_zip(zip_path, { "Bethesda-Archive-Manager.exe" }, { "new exe" });
	assert(@catch(update::install(zip_path, dir, "v1.1.0")) == update::INCOMPLETE_RELEASE);
	assert(read(dir, "Bethesda-Archive-Manager.exe") == "old exe");
	assert(update::read_installed_version(tmem, dir)!! == "v1.0.0");
}

fn void install_rolls_back() @test => @pool()
{
	String dir = test_dir("rollback");
	defer free(dir);
	put(dir, "Bethesda-Archive-Manager.exe", "old exe");
	put(dir, "raven.dll", "old dll");
	put(dir, "README.md", "old readme");
	update::write_installed_version(dir, "v1.0.0")!!;
	String zip_path = string::tformat("%s.zip", dir);
	make_zip(zip_path, { "Bethesda-Archive-Manager.exe", "raven.dll", "NEW.txt", "README.md" },
		{ "new exe", "new dll", "new file", "new readme" });

	// An open file (the C runtime opens without FILE_SHARE_DELETE) can't be
	// moved: the last file of the zip fails after the others were swapped.
	File locked = file::open(path::tnew(dir)!!.tappend("README.md")!!, "rb")!!;
	fault err = @catch(update::install(zip_path, dir, "v1.1.0"));
	locked.close()!!;
	assert(err == update::MOVE_FAILED, "install should fail on the open file");
	assert(read(dir, "Bethesda-Archive-Manager.exe") == "old exe", "rolled back");
	assert(read(dir, "raven.dll") == "old dll", "rolled back");
	assert(read(dir, "README.md") == "old readme");
	assert(!file::exists(path::tnew(dir)!!.tappend("NEW.txt")!!), "new files removed");
	assert(update::read_installed_version(tmem, dir)!! == "v1.0.0");
}
