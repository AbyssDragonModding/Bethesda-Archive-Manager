"""Generates src/upscale/vk_api.c3: the Vulkan functions the upscaler uses, as
pointers loaded at run time, with their signatures taken from lib/vulkan.c3l."""
import re, sys

root = sys.argv[1]
names = """CreateInstance DestroyInstance EnumeratePhysicalDevices GetPhysicalDeviceProperties
GetPhysicalDeviceProperties2 GetPhysicalDeviceMemoryProperties GetPhysicalDeviceQueueFamilyProperties
CreateDevice EnumerateDeviceExtensionProperties DestroyDevice GetDeviceQueue CreateCommandPool
DestroyCommandPool CreatePipelineLayout DestroyPipelineLayout CreateBuffer DestroyBuffer
GetBufferMemoryRequirements AllocateMemory FreeMemory BindBufferMemory GetBufferDeviceAddress MapMemory
CmdCopyBuffer CmdFillBuffer CreateShaderModule DestroyShaderModule CreateComputePipelines DestroyPipeline
AllocateCommandBuffers CreateFence DestroyFence ResetCommandBuffer BeginCommandBuffer EndCommandBuffer
QueueSubmit WaitForFences ResetFences CmdPipelineBarrier CmdBindPipeline CmdPushConstants CmdDispatch
DeviceWaitIdle""".split()

src = open(f"{root}/lib/vulkan.c3l/vk13.c3i", encoding="utf-8").read()
out = []
out.append("""<*
 The Vulkan functions the upscaler calls, loaded at run time from the
 system's Vulkan loader (vulkan-1.dll, libvulkan.so.1, libvulkan.1.dylib)
 instead of linked: BAM builds and starts without the Vulkan SDK, and a PC
 without Vulkan only loses the AI upscale. The types are lib/vulkan.c3l's.
 Generated from its declarations; keep the names as the library's.
*>
module bam::upscale::gpu;
import vulkan;
""")
fields = []
for n in names:
    m = re.search(r"^fn (.+?) (\w+) \((.*?)\) @cname\(\"vk" + n + r"\"\);", src, re.M)
    if not m:
        raise SystemExit("missing " + n)
    ret, fname, args = m.group(1), m.group(2), m.group(3)
    args = re.sub(r"\s*\*\s*", "* ", args).replace("* *", "**")
    out.append(f"alias Pfn{n} = fn {ret}({args});")
    fields.append((n, fname))
out.append("\nstruct VkApi\n{")
for n, f in fields:
    out.append(f"\tPfn{n} {f};")
out.append("}\n")
out.append("""<* Loads every entry point of VkApi through vkGetInstanceProcAddr (`instance` 0: only createInstance). *>
fn bool VkApi.load(&self, GetInstanceProcAddr gipa, VkInstance instance)
{
	if (instance == (VkInstance)0)
	{
		self.createInstance = (PfnCreateInstance)gipa((VkInstance)0, "vkCreateInstance");
		return self.createInstance != null;
	}""")
for n, f in fields:
    if n == "CreateInstance":
        continue
    out.append(f"\tself.{f} = (Pfn{n})gipa(instance, \"vk{n}\");")
    out.append(f"\tif (!self.{f}) return false;")
out.append("\treturn true;\n}")
open(f"{root}/src/upscale/vk_api.c3", "w", encoding="utf-8", newline="\n").write("\n".join(out) + "\n")
print("ok", len(fields))
