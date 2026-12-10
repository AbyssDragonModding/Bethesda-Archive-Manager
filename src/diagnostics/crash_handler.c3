<*
 Global crash capture.

 Panics (failed contracts, out of bounds...), fatal signals (POSIX) and
 unhandled SEH exceptions (Windows) are intercepted. A crash report is then
 written twice, as readable text (.log) and as structured data (.json), with:
 the reason and location, a symbolized stack trace, the thread, the current
 engine activity (what was being extracted / built), and the pool state.
 The next start of the application offers to open it.
*>
module bam::diagnostics;
import std::io, std::io::file, std::io::path, std::os, std::os::backtrace, std::thread;
import std::time, std::time::datetime, std::os::env, libc;
import bam::formats;
import bam::core::threading;

const String APP_VERSION = "1.2.1";

char[64] activity_buf @private;
char[512] target_buf @private;
sz activity_len @private;
sz target_len @private;
bool crashing @private;
PanicFn previous_panic @private;
Thread main_thread @private;

<* Records what the engine is doing, for crash reports. Cheap; call freely. *>
fn void set_activity(String op, String target)
{
	sz a = op.len < activity_buf.len ? op.len : activity_buf.len;
	sz t = target.len < target_buf.len ? target.len : target_buf.len;
	activity_buf[:a] = op[:a];
	target_buf[:t] = target[:t];
	activity_len = a;
	target_len = t;
}

fn String activity() @private => (String)activity_buf[:activity_len];
fn String activity_target() @private => (String)target_buf[:target_len];

fn void install_crash_handler()
{
	main_thread = thread::current();
	init_log();
	previous_panic = builtin::panic;
	builtin::panic = &on_panic;
	install_platform_handler();
}

fn void on_panic(String summary, String file, String function, int line, String fmt, any[] args) @private
{
	if (!crashing)
	{
		crashing = true;
		@pool()
		{
			String message = summary;
			if (fmt.len) message = string::tformat(fmt, ...args);
			write_crash_report("panic", message, file, function, line);
		};
	}
	previous_panic(summary, file, function, line, fmt, args);
}

fn void on_fatal(String kind, String message) @private
{
	if (crashing) return;
	crashing = true;
	@pool()
	{
		write_crash_report(kind, message, "", "", 0);
	};
}

fn String json_escape(String s) @private
{
	DString out;
	out.tinit(s.len + 8);
	foreach (c : s)
	{
		switch (c)
		{
			case '"': out.append("\\\"");
			case '\\': out.append("\\\\");
			case '\n': out.append("\\n");
			case '\r': out.append("\\r");
			case '\t': out.append("\\t");
			default:
				if (c < 0x20)
				{
					out.appendf("\\u%04x", c);
				}
				else
				{
					out.append_char(c);
				}
		}
	}
	return out.str_view();
}

<* Writes crash_<time>.log and crash_<time>.json. Returns the .log path. *>
fn String write_crash_report(String kind, String message, String file, String func, int line)
{
	DateTime now = datetime::now();
	String stamp = string::tformat("%04d%02d%02d_%02d%02d%02d", now.year, (int)now.month + 1, now.day, now.hour, now.min, now.sec);
	String dir = log_dir();
	String log_path = formats::path_join(tmem, dir, string::tformat("crash_%s.log", stamp));
	String json_path = formats::path_join(tmem, dir, string::tformat("crash_%s.json", stamp));
	String trace = backtrace::get(tmem) ?? "(stack trace unavailable)";
	bool on_main = thread::current().equals(main_thread);
	String thread_name = on_main ? "main (UI)" : "worker";
	int workers = 0;
	float cpu = 0;
	if (threading::global_pool)
	{
		workers = threading::global_pool.worker_count();
		cpu = threading::global_pool.cpu_usage();
	}
	String os_name = env::WIN32 ? "Windows" : (env::DARWIN ? "macOS" : "Linux");

	DString text;
	text.tinit(4096);
	text.appendf("Bethesda Archive Manager %s crashed\n", APP_VERSION);
	text.appendf("=================================================\n");
	text.appendf("Kind:      %s\nMessage:   %s\n", kind, message);
	text.appendf("Location:  %s:%d (%s)\n", file.len ? file : "unknown", line, func.len ? func : "unknown");
	text.appendf("Thread:    %s\n", thread_name);
	text.appendf("Activity:  %s %s\n", activity(), activity_target());
	text.appendf("Workers:   %d   CPU: %.1f%%\n", workers, cpu);
	text.appendf("System:    %s, %d cores\n\nStack trace:\n%s\n", os_name, os::num_cpu(), trace);
	(void)file::save(log_path, text.str_view());

	DString json;
	json.tinit(4096);
	json.appendf("{\n  \"app\": \"Bethesda Archive Manager\",\n  \"version\": \"%s\",\n", APP_VERSION);
	json.appendf("  \"time\": \"%s\",\n  \"kind\": \"%s\",\n  \"message\": \"%s\",\n", stamp, kind, json_escape(message));
	json.appendf("  \"location\": { \"file\": \"%s\", \"function\": \"%s\", \"line\": %d },\n", json_escape(file), json_escape(func), line);
	json.appendf("  \"thread\": \"%s\",\n", thread_name);
	json.appendf("  \"engine\": { \"activity\": \"%s\", \"target\": \"%s\", \"workers\": %d, \"cpu_percent\": %.1f },\n",
		json_escape(activity()), json_escape(activity_target()), workers, cpu);
	json.appendf("  \"system\": { \"os\": \"%s\", \"cores\": %d },\n", os_name, os::num_cpu());
	json.appendf("  \"stack\": \"%s\"\n}\n", json_escape(trace));
	(void)file::save(json_path, json.str_view());

	(void)file::save(formats::path_join(tmem, dir, "last_crash.txt"), log_path);
	io::eprintfn("Crash report written to %s", log_path);
	return log_path;
}

<* The report left by a previous crash, if any (and forgets it). *>
fn String? take_previous_crash(Allocator allocator)
{
	@pool()
	{
		String marker = formats::path_join(tmem, log_dir(), "last_crash.txt");
		char[] text = file::load(allocator, marker)!;
		(void)file::delete(marker);
		return ((String)text).trim();
	};
}

module bam::diagnostics @feat(WIN32);
import std::os::win32;

UnhandledExceptionFilter previous_filter @private;

fn void install_platform_handler() @private
{
	previous_filter = win32::setUnhandledExceptionFilter(&on_exception);
}

fn Win32_LONG on_exception(ExceptionPointers* info) @private
{
	@pool()
	{
		uint code = info.exception_record.exception_code;
		String what;
		switch (code)
		{
			case 0xC0000005: what = "Access violation";
			case 0xC00000FD: what = "Stack overflow";
			case 0xC0000094: what = "Integer divide by zero";
			case 0xC000001D: what = "Illegal instruction";
			case 0xC0000374: what = "Heap corruption";
			case 0xC0000409: what = "Stack buffer overrun";
			default: what = "Unhandled exception";
		}
		on_fatal("exception", string::tformat("%s (0x%08X) at %p", what, code, info.exception_record.exception_address));
	};
	if (previous_filter) return previous_filter(info);
	return win32::EXCEPTION_EXECUTE_HANDLER;
}

module bam::diagnostics @feat(!WIN32);
import libc;

fn void install_platform_handler() @private
{
	libc::signal(libc::SIGSEGV, &on_signal);
	libc::signal(libc::SIGFPE, &on_signal);
	libc::signal(libc::SIGILL, &on_signal);
	libc::signal(libc::SIGABRT, &on_signal);
	// a mapped archive that shrank or a disk that went away (macOS sends this for most bad accesses)
	libc::signal(libc::SIGBUS, &on_signal);
}

fn void on_signal(CInt sig) @private
{
	String name;
	switch (sig)
	{
		case libc::SIGSEGV: name = "SIGSEGV (invalid memory access)";
		case libc::SIGFPE: name = "SIGFPE (arithmetic error)";
		case libc::SIGILL: name = "SIGILL (illegal instruction)";
		case libc::SIGABRT: name = "SIGABRT (abort)";
		case libc::SIGBUS: name = "SIGBUS (bad memory access: a file changed or a disk went away?)";
		default: name = "fatal signal";
	}
	on_fatal("signal", name);
	libc::signal(sig, (SignalFunction)null);
	libc::raise(sig);
}
