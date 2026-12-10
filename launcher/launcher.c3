<*
 Bethesda Archive Manager launcher: checks GitHub for a newer release,
 downloads and installs it without asking, then starts the app.

   Bethesda-Archive-Manager-Launcher [args...]   check, then start the app with args
   ... --settings      (or hold Shift while starting) stay open: change settings, start by hand
   ... --check-ui      build the window without showing it (packaging smoke test)

 Nothing here may keep the app from starting: being offline, GitHub's rate
 limit, a bad download or a failed install only show a quiet line, and the
 installed version starts. The update itself (versions, checking the zip,
 swapping the files with a rollback) is in src/update/update.c3.

 A separate exe because a running exe can't be overwritten on Windows: the
 launcher replaces the app while it is not running. Its own exe and
 raven.dll, which are in use, are renamed out of the way instead (Windows
 allows that) and deleted at the next start. Linux and macOS work the same
 way (a running program's file can be renamed there too). The download for
 this system is picked by update::asset_name; on macOS the launcher is the
 app bundle's main program and updates the files of Contents/MacOS.

 For testing, BAM_UPDATE_URL replaces the GitHub API address (e.g. a local
 http:// server answering like /releases/latest).
*>
module bam::launcher;
import std::io, std::io::path, std::io::file, std::collections::list, std::os::process, std::os::env, std::thread, std::atomic;
import raven;
import bam::update, bam::platform, bam::launcher::http;

const char[] LAUNCHER_XML = $embed("../resources/ui/launcher.xml");
const char[] LOGO_RGBA = $embed("../resources/icons/app-icon-128.rgba");
const int LOGO_SIZE = 128;

<* What the worker thread has got to; the window follows it on a timer. *>
enum Stage : int
{
	CHECKING,
	CHECK_FAILED,
	UP_TO_DATE,
	FOUND,
	DOWNLOADING,
	VERIFYING,
	INSTALLING,
	INSTALLED,
	UPDATE_FAILED,
}

struct Shared
{
	Atomic{int} stage;
	fault error;              // written before the stage that reports it
	update::Release release;  // written before FOUND
	http::Progress progress;
}

struct Ui
{
	Window window;
	Label version;
	Label status;
	Label detail;
	ProgressBar progress;
	Checkbox auto_check;
	Button btn_start;
}

Shared shared;
Ui ui;
String install_dir;
String installed;           // "" for a build without version.txt
String[] app_args;          // passed on to the app
update::Settings settings;
bool manual;                // --settings or Shift: no automatic start
Stage shown = CHECKING;
double start_at = -1;       // when the app is started on its own (raven::get_time)
Thread worker;
bool worker_running;

fn int main(String[] args) @winmain
{
	return run(platform::command_line_args(mem, args));
}

fn int run(String[] args)
{
	// the folder of the launcher's own exe (args[0] is its full path, see platform::command_line_args)
	install_dir = exe_dir(args.len > 0 ? args[0] : "");
	bool check_ui;
	List{String} rest;
	rest.init(mem);
	foreach (i, a : args)
	{
		if (i == 0) continue;
		switch (a)
		{
			case "--check-ui": check_ui = true;
			case "--settings": manual = true;
			default: rest.push(a);
		}
	}
	app_args = rest.to_array(mem);
	if (check_ui)
	{
		platform::use_parent_console();
		return run_check_ui();
	}
	if (shift_held()) manual = true;

	update::cleanup(install_dir);
	settings = update::load_settings(install_dir);
	installed = update::read_installed_version(mem, install_dir) ?? "";

	if (catch err = raven::init(Backend.DEFAULT))
	{
		// no window at all: still start the app
		return start_app() ? 0 : 1;
	}
	defer raven::shutdown();
	raven::look_set(system_prefers_dark() ? Look.NATIVE_DARK : Look.NATIVE_LIGHT);
	if (catch build_window())
	{
		return start_app() ? 0 : 1;
	}

	@pool()
	{
		ui.version.set_text(installed.len ? string::tformat("Installed: %s", installed).zstr_tcopy() : "Developer build");
	};
	ui.auto_check.set_checked(settings.check_for_updates);
	if (!settings.check_for_updates || installed.len == 0)
	{
		ui.status.set_text(installed.len == 0 ? "This build has no version number, so it isn't updated." : "Update check is off.");
		ready_to_start(0.6);
	}
	else
	{
		begin_worker(&check_main);
	}
	raven::timer_create(0.05, true, &on_tick, null);
	ui.window.show();
	while (raven::wait_frame(-1.0)) {}
	if (worker_running)
	{
		shared.progress.cancel.store(true);
		(void)worker.join();
	}
	return 0;
}

fn String exe_dir(String exe) => @pool()
{
	Path? p = path::tnew(exe);
	if (catch p) return ".".copy(mem);
	String dir = p.dirname();
	return (dir.len ? dir : ".").copy(mem);
}

// ---------------------------------------------------------------- window

macro find(Widget root, String $name, $Type)
{
	Widget w = root.find($name);
	if (w == raven::INVALID_ID) io::eprintn("launcher.xml: missing " +++ $name);
	return ($Type)w;
}

fn void? build_window()
{
	Widget content = raven::widget_create_from_xml((ZString)LAUNCHER_XML.ptr, LAUNCHER_XML.len)!;
	ui.window = raven::window_create("Bethesda Archive Manager", 620, 290, WindowFlags.CUSTOM_HEADER | WindowFlags.NO_RESIZE | WindowFlags.HIDDEN);
	ui.window.set_content(content);
	ui.window.center();
	find(content, "header", HeaderBar).set_buttons(HeaderButtons.CLOSE | HeaderButtons.MINIMIZE);
	ui.version = find(content, "version", Label);
	ui.status = find(content, "status", Label);
	ui.detail = find(content, "detail", Label);
	ui.progress = find(content, "progress", ProgressBar);
	ui.auto_check = find(content, "auto_check", Checkbox);
	ui.btn_start = find(content, "btn_start", Button);
	Image logo = find(content, "logo", Image);
	if (try tex = raven::texture_create_from_pixels((char*)LOGO_RGBA.ptr, LOGO_SIZE, LOGO_SIZE)) logo.set_texture(tex);
	ui.auto_check.set_changed_callback(&on_auto_check, null);
	ui.window.set_close_callback(&on_close, null);
	raven::action_set_default_handler(&on_action, null);
}

fn int run_check_ui()
{
	if (catch err = raven::init(Backend.NULL))
	{
		io::eprintfn("raven init failed: %s", err);
		return 1;
	}
	defer raven::shutdown();
	if (catch err = build_window())
	{
		io::eprintfn("launcher layout failed: %s", err);
		return 1;
	}
	Widget root = ui.window.get_content();
	int missing;
	foreach (String n : { "header", "logo", "version", "status", "detail", "progress", "auto_check", "btn_start" })
	{
		if (root.find(n.zstr_tcopy()) == raven::INVALID_ID)
		{
			io::eprintfn("missing widget: %s", n);
			missing++;
		}
	}
	if (LOGO_RGBA.len != LOGO_SIZE * LOGO_SIZE * 4)
	{
		io::eprintn("app-icon-128.rgba has the wrong size");
		missing++;
	}
	if (missing) return 1;
	io::printn("launcher ui ok");
	return 0;
}

fn void show(Widget w, bool visible) => w.set_visibility(visible ? Visibility.VISIBLE : Visibility.COLLAPSED);

fn void set_status(String status, String detail = "") => @pool()
{
	ui.status.set_text(status.zstr_tcopy());
	ui.detail.set_text(detail.zstr_tcopy());
}

<* Starts the app after `delay` seconds, or shows a Start button in manual mode. *>
fn void ready_to_start(double delay)
{
	ui.progress.set_visibility(Visibility.HIDDEN);
	ui.window.set_taskbar_progress(TaskbarProgress.NONE, 0);
	if (manual)
	{
		show(ui.btn_start, true);
		return;
	}
	start_at = raven::get_time() + delay;
}

fn String describe(fault err)
{
	switch (err)
	{
		case http::OFFLINE: return "No connection to GitHub.";
		case http::RATE_LIMITED: return "GitHub is limiting requests right now; the launcher will try again next time.";
		case http::NOT_FOUND: return "No release was found on GitHub.";
		case update::NO_ASSET: return "The latest release has no download for this system yet.";
		case http::NO_CURL: return "The curl command wasn't found: install curl to get updates.";
		case update::SIZE_MISMATCH:
		case update::CHECKSUM_MISMATCH: return "The download was damaged (its checksum doesn't match).";
		case update::INCOMPLETE_RELEASE: return "The download is missing files.";
		case update::MOVE_FAILED: return "A file of the app is in use: close Bethesda Archive Manager and try again.";
		case http::CANCELLED: return "Cancelled.";
		default: return "Something went wrong talking to GitHub.";
	}
}

// ---------------------------------------------------------------- following the worker

fn void on_tick(Id timer, void* user_data)
{
	if (start_at >= 0 && raven::get_time() >= start_at)
	{
		start_at = -1;
		if (start_app())
		{
			raven::quit(0);
		}
		else
		{
			set_status("Couldn't start Bethesda Archive Manager.", string::tformat("%s should be in the same folder as the launcher.", update::APP_EXE));
			show(ui.btn_start, true);
		}
		return;
	}
	Stage stage = (Stage)shared.stage.load();
	if (stage == DOWNLOADING) show_download_progress();
	if (stage == shown) return;
	shown = stage;
	@pool()
	{
		switch (stage)
		{
			case CHECKING:
				break;
			case CHECK_FAILED:
				join_worker();
				set_status("Couldn't check for updates.", describe(shared.error));
				ready_to_start(1.6);
			case UP_TO_DATE:
				join_worker();
				set_status("You have the latest version.");
				ready_to_start(0.5);
			case FOUND:
				// the worker goes straight on to the download
				set_status(string::tformat("Version %s is available.", shared.release.tag));
			case DOWNLOADING:
				ui.progress.set_value(0);
				ui.progress.set_visibility(Visibility.VISIBLE);
				set_status(string::tformat("Downloading %s…", shared.release.tag));
			case VERIFYING:
				ui.progress.set_value(1);
				set_status("Checking the download…");
			case INSTALLING:
				set_status(string::tformat("Installing %s…", shared.release.tag));
			case INSTALLED:
				join_worker();
				installed = shared.release.tag.copy(mem);
				ui.version.set_text(string::tformat("Installed: %s", installed).zstr_tcopy());
				set_status(string::tformat("Updated to %s.", installed));
				ready_to_start(0.6);
			case UPDATE_FAILED:
				join_worker();
				set_status("The update didn't work; starting the installed version.", describe(shared.error));
				ui.window.set_taskbar_progress(TaskbarProgress.ERROR, 1);
				ready_to_start(3.0);
		}
	};
}

fn void show_download_progress() => @pool()
{
	long got = shared.progress.received.load();
	long total = shared.progress.total.load();
	if (total <= 0) total = shared.release.size;
	float f = total > 0 ? (float)((double)got / (double)total) : 0;
	ui.progress.set_value(f);
	ui.window.set_taskbar_progress(TaskbarProgress.NORMAL, f);
	ui.detail.set_text(string::tformat("%.1f of %.1f MB", got / 1048576.0, total / 1048576.0).zstr_tcopy());
}

fn void on_action(Id sender, ZString action, void* user_data)
{
	switch (action.str_view())
	{
		case "launcher.start":
			manual = false;
			show(ui.btn_start, false);
			ready_to_start(0);
	}
}

fn void on_auto_check(Id checkbox, CInt checked, void* user_data)
{
	settings.check_for_updates = checked != 0;
	(void)update::save_settings(install_dir, &settings);
}

fn CInt on_close(Id window, void* user_data)
{
	Stage stage = (Stage)shared.stage.load();
	// half a swap of the files must not be left behind: installing finishes first
	if (worker_running && (stage == VERIFYING || stage == INSTALLING)) return raven::FALSE;
	shared.progress.cancel.store(true);
	return raven::TRUE;
}

// ---------------------------------------------------------------- worker thread

fn void begin_worker(ThreadFn f)
{
	worker_running = true;
	if (catch worker.create(f, null))
	{
		worker_running = false;
		shared.error = http::HTTP_ERROR;
		shared.stage.store(Stage.CHECK_FAILED.ordinal);
	}
}

fn void join_worker()
{
	if (!worker_running) return;
	(void)worker.join();
	worker_running = false;
}

fn String api_url() => env::tget_var("BAM_UPDATE_URL") ?? update::LATEST_RELEASE_URL;

fn int check_main(void* arg)
{
	@pool_init(mem, 1024 * 1024)
	{
		String? body = http::get_text(tmem, api_url());
		if (catch err = body) return fail(Stage.CHECK_FAILED, err);
		update::Release? r = update::parse_release(mem, body);
		if (catch err = r) return fail(Stage.CHECK_FAILED, err);
		shared.release = r;
		if (!update::is_newer(r.tag, installed))
		{
			shared.stage.store(Stage.UP_TO_DATE.ordinal);
			return 0;
		}
		shared.stage.store(Stage.FOUND.ordinal);
		return install_release(&shared.release);
	};
}

fn int fail(Stage stage, fault err)
{
	shared.error = err;
	shared.stage.store(stage.ordinal);
	return 1;
}

<* Downloads, checks and installs the release, on the worker thread. *>
fn int install_release(update::Release* r)
{
	@pool()
	{
		Path work = path::tnew(install_dir)!!.tappend(update::WORK_DIR)!!;
		(void)path::mkdir(work, true);
		String zip_path = work.tappend(r.asset)!!;
		shared.stage.store(Stage.DOWNLOADING.ordinal);
		if (catch err = http::download(r.url, zip_path, &shared.progress)) return fail(Stage.UPDATE_FAILED, err);
		shared.stage.store(Stage.VERIFYING.ordinal);
		if (catch err = update::verify_download(zip_path, r.size, r.sha256))
		{
			(void)file::delete(zip_path);
			return fail(Stage.UPDATE_FAILED, err);
		}
		shared.stage.store(Stage.INSTALLING.ordinal);
		fault err = @catch(update::install(zip_path, install_dir, r.tag));
		(void)file::delete(zip_path);
		if (err) return fail(Stage.UPDATE_FAILED, err);
		shared.stage.store(Stage.INSTALLED.ordinal);
	};
	return 0;
}

// ---------------------------------------------------------------- starting the app

fn bool start_app() => @pool()
{
	String exe = path::tnew(install_dir)!!.tappend(update::APP_EXE)!!;
	List{String} cmd;
	cmd.init(tmem);
	cmd.push(exe);
	cmd.push_all(app_args);
	Process? p = process::spawn(cmd.array_view(), SpawnOptions.INHERIT_ENV | SpawnOptions.INHERIT_STDIO | SpawnOptions.NO_PATH_SEARCH);
	if (catch p) return false;
	p.destroy();   // closes the handles; the app keeps running
	return true;
}

// ---------------------------------------------------------------- Windows

module bam::launcher @feat(WIN32);
import std::os::win32;

extern fn short get_async_key_state(CInt key) @cname("GetAsyncKeyState");

fn bool shift_held() => (get_async_key_state(0x10) & 0x8000) != 0;   // VK_SHIFT

<* Windows' "apps use dark mode" setting (dark when it can't be read, like the app). *>
fn bool system_prefers_dark()
{
	uint value;
	Win32_DWORD size = 4;
	Win32_LSTATUS status = win32::regGetValueA(win32::HKEY_CURRENT_USER,
		"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", "AppsUseLightTheme",
		win32::RRF_RT_REG_DWORD, null, &value, &size);
	return status != 0 || value == 0;
}

// ---------------------------------------------------------------- Linux, macOS

module bam::launcher @feat(!WIN32);
import std::os::process, std::os::env;

<* No way to read the keyboard before a window is open: --settings does it. *>
fn bool shift_held() => false;

<* The system's dark mode, read as the app does (detection.c3); dark when it can't be read. *>
fn bool system_prefers_dark() => @pool()
{
	char[512] buf;
	$if env::DARWIN:
		String? out = process::run_capture_stdout(&buf, { "defaults", "read", "-g", "AppleInterfaceStyle" });
		if (try out) return out.contains("Dark");
		return false;   // the key is missing in light mode
	$else
		String? out = process::run_capture_stdout(&buf, { "gsettings", "get", "org.gnome.desktop.interface", "color-scheme" });
		if (try out) return out.contains("dark");
		String? gtk = env::tget_var("GTK_THEME");
		if (try gtk) return gtk.to_lower_tcopy().contains("dark");
		return true;
	$endif
}
