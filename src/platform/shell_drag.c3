<*
 Dragging files out of the window into the file manager.

 Windows: the paths become a shell data object (the same one Explorer
 makes for its own files, with CF_HDROP and the shell formats) and the
 system drag loop runs with the default drop source, so Explorer, the
 desktop and any other drop target copy real files.
 Elsewhere this returns false: the caller offers Extract Selected instead.
*>
module bam::platform;
import std::os::env;

const uint DROPEFFECT_COPY = 1;
const int DRAGDROP_S_DROP = 0x00040100;

struct Guid @private
{
	uint data1;
	ushort data2;
	ushort data3;
	char[8] data4;
}

const Guid IID_IDATAOBJECT @private = { 0x0000010E, 0, 0, { 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };

module bam::platform @feat(WIN32);
import std::io, bam::diagnostics;

extern fn int ole_initialize(void* reserved) @cname("OleInitialize");
extern fn void co_task_mem_free(void* p) @cname("CoTaskMemFree");
extern fn int sh_parse_display_name(WString name, void* bind_ctx, void** pidl, uint sfgao_in, uint* sfgao_out) @cname("SHParseDisplayName");
extern fn void* il_find_last_id(void* pidl) @cname("ILFindLastID");
extern fn int sh_create_data_object(void* pidl_folder, uint count, void** pidls, void* inner, Guid* riid, void** out) @cname("SHCreateDataObject");
extern fn int sh_do_drag_drop(void* hwnd, void* data_object, void* drop_source, uint effects, uint* effect) @cname("SHDoDragDrop");

alias ComRelease @private = fn uint(void* self);

fn void com_release(void* object) @private
{
	void** vtable = *(void***)object;
	((ComRelease)vtable[2])(object);
}

<*
 Runs a system drag of the files `paths` (existing, absolute) from the
 window `hwnd`, while the mouse button is held. Returns once the user
 dropped or cancelled: true when a target took the files.
*>
fn bool drag_files(uptr hwnd, String[] paths)
{
	if (!paths.len) return false;
	(void)ole_initialize(null);  // the system drag loop needs OLE on this thread (S_FALSE when already done)
	// the shell wants the parent folder and the items relative to it: all the
	// paths given here are in one folder
	String parent = paths[0].path_tdirname() ?? "";
	WString? parent_wide = parent.to_temp_wstring();
	if (catch parent_wide) return false;
	void* folder;
	uint attributes;
	int hr = sh_parse_display_name(parent_wide, null, &folder, 0, &attributes);
	if (hr < 0)
	{
		diagnostics::log_info(string::tformat("drag: SHParseDisplayName(%s) = 0x%08x", parent, hr));
		return false;
	}
	defer co_task_mem_free(folder);

	void*[] pidls = mem::talloc_array(void*, paths.len);
	void*[] children = mem::talloc_array(void*, paths.len);
	uint count = 0;
	defer
	{
		for (uint i = 0; i < count; i++) co_task_mem_free(pidls[i]);
	}
	foreach (p : paths)
	{
		WString? wide = p.to_temp_wstring();
		if (catch wide) return false;
		hr = sh_parse_display_name(wide, null, &pidls[count], 0, &attributes);
		if (hr < 0)
		{
			diagnostics::log_info(string::tformat("drag: SHParseDisplayName(%s) = 0x%08x", p, hr));
			return false;
		}
		children[count] = il_find_last_id(pidls[count]);
		count++;
	}
	void* data;
	hr = sh_create_data_object(folder, count, children.ptr, null, &IID_IDATAOBJECT, &data);
	if (hr < 0 || !data)
	{
		diagnostics::log_info(string::tformat("drag: SHCreateDataObject = 0x%08x", hr));
		return false;
	}
	defer com_release(data);
	uint effect;
	hr = sh_do_drag_drop((void*)hwnd, data, null, DROPEFFECT_COPY, &effect);
	if (hr < 0) diagnostics::log_info(string::tformat("drag: SHDoDragDrop = 0x%08x", hr));
	return hr == DRAGDROP_S_DROP && effect != 0;
}

module bam::platform @feat(!WIN32);

fn bool drag_files(uptr hwnd, String[] paths) => false;
