<*
 The app is linked as a Windows GUI program, so starting it from Explorer
 opens no console window. When it is run from a terminal for the
 command-line modes, its output goes back to that terminal.
*>
module bam::platform @feat(WIN32);
import std::io, std::os::win32;
import libc;

extern fn CInt attach_console(uint process_id) @cname("AttachConsole");
extern fn void* get_std_handle(uint which) @cname("GetStdHandle");
extern fn Char16* get_command_line_w() @cname("GetCommandLineW");
extern fn Char16** command_line_to_argv_w(Char16* cmd_line, CInt* argc) @cname("CommandLineToArgvW");
extern fn void* local_free(void* mem) @cname("LocalFree");

const uint ATTACH_PARENT_PROCESS = 0xFFFF_FFFF;
const uint STD_OUTPUT_HANDLE = (uint)-11;

<*
 Sends stdout / stderr to the console of the terminal that started the app.
 Does nothing when the output is already redirected (a pipe or a file,
 as for worker processes) or when there is no such terminal.
*>
fn void use_parent_console()
{
	void* out = get_std_handle(STD_OUTPUT_HANDLE);
	if (out && (iptr)out != -1) return;   // INVALID_HANDLE_VALUE is -1
	if (!attach_console(ATTACH_PARENT_PROCESS)) return;
	libc::freopen("CONOUT$", "w", libc::stdout());
	libc::freopen("CONOUT$", "w", libc::stderr());
	(void)io::printn();   // the shell prompt is already printed: start on a fresh line
}

<* Full path of the running executable (worker processes are started from it). *>
fn String own_exe_path(Allocator allocator)
{
	Char16[1024] buf;
	uint n = win32::getModuleFileNameW(null, &buf, (uint)buf.len);
	if (n == 0 || n >= buf.len) return "";
	return string::from_utf16(allocator, buf[:n]) ?? "";
}

<*
 The arguments, program name first, from the full command line. The GUI
 entry point gets only the part after the program name, and
 CommandLineToArgvW turns an empty one into the exe's path: starting the
 app without arguments then looked like opening its own exe.
*>
fn String[] command_line_args(Allocator allocator)
{
	CInt argc;
	Char16** argv = command_line_to_argv_w(get_command_line_w(), &argc);
	if (!argv) return {};
	defer local_free(argv);
	String[] out = alloc::alloc_array(allocator, String, argc);
	for (CInt i = 0; i < argc; i++)
	{
		Char16* a = argv[i];
		sz n = 0;
		while (a[n]) n++;
		out[i] = string::from_utf16(allocator, a[:n]) ?? "";
	}
	if (argc > 0) out[0] = own_exe_path(allocator);   // the real path, not how it was typed
	return out;
}

module bam::platform @feat(!WIN32);

fn void use_parent_console() {}
fn String own_exe_path(Allocator allocator) => "";
