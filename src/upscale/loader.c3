<*
 Finds the system's Vulkan loader at run time. Raven already draws with
 Vulkan, so on Windows and Linux the loader is normally there (and already
 loaded); macOS has none unless MoltenVK is installed, and then no
 cooperative matrices, so the AI upscale says so instead of starting.
*>
module bam::upscale::gpu;
import vulkan;

alias GetInstanceProcAddr = fn PFN_vkVoidFunction(VkInstance instance, ZString name);

VkApi api;
GetInstanceProcAddr gipa @private;
bool tried_loader @private;

<* Opens the Vulkan loader once; false when there is none. *>
fn bool load_vulkan()
{
	if (tried_loader) return gipa != null;
	tried_loader = true;
	void* proc = find_get_instance_proc_addr();
	if (!proc) return false;
	gipa = (GetInstanceProcAddr)proc;
	if (!api.load(gipa, (VkInstance)0))
	{
		gipa = null;
		return false;
	}
	return true;
}

<* The instance-level entry points, once an instance exists. *>
fn bool load_instance_functions(VkInstance instance) => gipa != null && api.load(gipa, instance);

module bam::upscale::gpu @feat(WIN32);

extern fn void* load_library(ZString name) @cname("LoadLibraryA") @private;
extern fn void* get_proc_address(void* lib, ZString name) @cname("GetProcAddress") @private;

fn void* find_get_instance_proc_addr() @private
{
	void* lib = load_library("vulkan-1.dll");
	if (!lib) return null;
	return get_proc_address(lib, "vkGetInstanceProcAddr");
}

module bam::upscale::gpu @feat(!WIN32);
import std::os;

extern fn void* dlopen(ZString name, CInt flags) @cname("dlopen") @private;
extern fn void* dlsym(void* handle, ZString name) @cname("dlsym") @private;

const CInt RTLD_NOW @private = 2;

fn void* find_get_instance_proc_addr() @private
{
	ZString[3] names = env::DARWIN
		? { "libvulkan.1.dylib", "libvulkan.dylib", "libMoltenVK.dylib" }
		: { "libvulkan.so.1", "libvulkan.so", "" };
	foreach (n : names)
	{
		if (!n || !n[0]) continue;
		void* lib = dlopen(n, RTLD_NOW);
		if (!lib) continue;
		void* f = dlsym(lib, "vkGetInstanceProcAddr");
		if (f) return f;
	}
	return null;
}
