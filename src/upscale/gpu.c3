<*
 Vulkan compute context for running the upscaling networks on the tensor
 cores (VK_KHR_cooperative_matrix), ported from TextureUp. No descriptor
 sets: every buffer reaches the shaders as a buffer device address in the
 push constants.

 It is its own VkInstance and VkDevice on a compute queue (a compute-only
 family when there is one), apart from Raven's renderer: the two share the
 GPU, not Vulkan objects. Every call goes through `api` (vk_api.c3), loaded
 at run time, so BAM starts on PCs without Vulkan.
*>
module bam::upscale::gpu;
import vulkan;
import std::core::mem, std::core::string;
import bam::diagnostics;

faultdef NO_VULKAN, NO_DEVICE, NO_COOPMAT, VK_FAILED, NO_MEMORY_TYPE, GPU_OUT_OF_MEMORY;

const uint PUSH_CONSTANT_SIZE = 128;
const uint VENDOR_NVIDIA = 0x10DE;

// Flag bits as plain VkFlags (the library keeps them in typed constdefs).
const uint MEM_DEVICE_LOCAL = (uint)vk::VkMemoryPropertyFlagBits.DEVICE_LOCAL_BIT;
const uint MEM_HOST_VISIBLE = (uint)vk::VkMemoryPropertyFlagBits.HOST_VISIBLE_BIT;
const uint MEM_HOST_COHERENT = (uint)vk::VkMemoryPropertyFlagBits.HOST_COHERENT_BIT;
const uint MEM_HOST_CACHED = (uint)vk::VkMemoryPropertyFlagBits.HOST_CACHED_BIT;
const uint STAGE_COMPUTE = (uint)vk::VkShaderStageFlagBits.COMPUTE_BIT;
const uint ALL_COMMANDS = (uint)vk::VkPipelineStageFlagBits.ALL_COMMANDS_BIT;

struct GpuBuffer
{
	vk::VkBuffer buffer;
	vk::VkDeviceMemory memory;
	vk::VkDeviceAddress addr;
	sz size;
	void* mapped;
}

enum MemKind
{
	DEVICE,         // device local, GPU only
	HOST_UPLOAD,    // host visible + coherent (write combined is fine)
	HOST_READBACK,  // host visible + coherent + cached when available
}

struct Context
{
	vk::VkInstance instance;
	vk::VkPhysicalDevice pd;
	vk::VkDevice device;
	vk::VkQueue queue;
	uint queue_family;
	vk::VkPhysicalDeviceMemoryProperties mem_props;
	uint subgroup_size;
	uint vendor;
	char[256] device_name;
	ulong vram_bytes;
	bool f16_accumulate;     // 16x16x16 fp16 * fp16 -> fp16 is offered
	bool f32_accumulate;     // 16x16x16 fp16 * fp16 -> fp32 is offered
	vk::VkCommandPool pool;
	vk::VkPipelineLayout layout;
	vk::VkCommandBuffer setup_cmd;
	vk::VkFence setup_fence;
}

macro void? check(vk::VkResult r, String what)
{
	if (r != vk::VkResult.SUCCESS)
	{
		@pool()
		{
			diagnostics::log_info(string::tformat("upscale: %s failed: %d", what, (int)r));
		};
		if (r == vk::VkResult.ERROR_OUT_OF_DEVICE_MEMORY || r == vk::VkResult.ERROR_OUT_OF_HOST_MEMORY) return GPU_OUT_OF_MEMORY~;
		return VK_FAILED~;
	}
}

fn String Context.name(&self) => ((ZString)&self.device_name).str_view();

struct CoopSupport
{
	bool f16;
	bool f32;
}

<* What the best device can do: its name, and whether it has fp16 cooperative matrices. *>
struct DeviceChoice
{
	vk::VkPhysicalDevice pd;
	char[256] name;
	uint vendor;
	CoopSupport coop;
	bool found;          // a Vulkan 1.3 device with the extension
}

fn bool has_extension(vk::VkPhysicalDevice pd, ZString ext) @private
{
	uint n;
	if (api.enumerateDeviceExtensionProperties(pd, null, &n, null) != vk::VkResult.SUCCESS || n == 0) return false;
	bool found;
	@pool()
	{
		vk::VkExtensionProperties[] props = mem::talloc_array(vk::VkExtensionProperties, n);
		api.enumerateDeviceExtensionProperties(pd, null, &n, props.ptr);
		foreach (&p : props[:n])
		{
			if (((ZString)&p.extensionName).str_view() == ext.str_view()) found = true;
		}
	};
	return found;
}

<*
 The best device for the networks: Vulkan 1.3 with fp16 cooperative
 matrices, discrete GPUs first. `first_name` is the first GPU seen, for the
 message when none can.
*>
fn DeviceChoice? pick_device(vk::VkInstance instance, char[256]* first_name) @private
{
	uint count;
	api.enumeratePhysicalDevices(instance, &count, null);
	if (count == 0) return NO_DEVICE~;
	vk::VkPhysicalDevice[16] devices;
	if (count > 16) count = 16;
	api.enumeratePhysicalDevices(instance, &count, &devices);
	PfnGetCoopMatrixProperties get_coop = load_coop_properties(instance);

	DeviceChoice best;
	int best_score = -1;
	for (uint i = 0; i < count; i++)
	{
		vk::VkPhysicalDeviceProperties props;
		api.getPhysicalDeviceProperties(devices[i], &props);
		if (i == 0) (*first_name)[..] = props.deviceName[..];
		if (props.apiVersion < vk::VK_API_VERSION_1_3) continue;
		if (!get_coop || !has_extension(devices[i], COOPMAT_EXTENSION)) continue;
		CoopSupport sup = query_coop(get_coop, devices[i]);
		if (!sup.f16 && !sup.f32) continue;
		int score = props.deviceType == vk::VkPhysicalDeviceType.DISCRETE_GPU ? 10 : 1;
		if (score <= best_score) continue;
		best_score = score;
		best = { .pd = devices[i], .vendor = props.vendorID, .coop = sup, .found = true };
		best.name[..] = props.deviceName[..];
	}
	if (!best.found) return NO_COOPMAT~;
	return best;
}

fn vk::VkInstance? create_instance() @private
{
	if (!load_vulkan()) return NO_VULKAN~;
	vk::VkApplicationInfo app = {
		.sType = vk::VkStructureType.APPLICATION_INFO,
		.pApplicationName = "Bethesda Archive Manager",
		.applicationVersion = 1,
		.pEngineName = "BAM upscale",
		.engineVersion = 1,
		.apiVersion = vk::VK_API_VERSION_1_3,
	};
	vk::VkInstanceCreateInfo ici = { .sType = vk::VkStructureType.INSTANCE_CREATE_INFO, .pApplicationInfo = &app };
	vk::VkInstance instance;
	if (api.createInstance(&ici, null, &instance) != vk::VkResult.SUCCESS) return NO_VULKAN~;
	if (!load_instance_functions(instance)) return NO_VULKAN~;
	return instance;
}

<* What this PC offers, without creating a device: for the dialog's enabled state. *>
struct Probe
{
	fault error;          // NO_VULKAN, NO_DEVICE, NO_COOPMAT; null: the AI upscale works
	char[256] name;       // the device used (or the first one, when none can)
	uint vendor;
}

fn Probe probe()
{
	Probe p;
	vk::VkInstance? instance = create_instance();
	if (catch err = instance)
	{
		p.error = err;
		return p;
	}
	defer api.destroyInstance(instance, null);
	DeviceChoice? c = pick_device(instance, &p.name);
	if (catch err = c)
	{
		p.error = err;
		return p;
	}
	p.name[..] = c.name[..];
	p.vendor = c.vendor;
	return p;
}

fn String Probe.device(&self) => ((ZString)&self.name).str_view();

fn void? Context.init(&self)
{
	*self = {};
	self.instance = create_instance()!;
	char[256] first;
	DeviceChoice c = pick_device(self.instance, &first)!;
	self.pd = c.pd;
	self.vendor = c.vendor;
	self.f16_accumulate = c.coop.f16;
	self.f32_accumulate = c.coop.f32;

	vk::VkPhysicalDeviceSubgroupProperties sg = { .sType = vk::VkStructureType.PHYSICAL_DEVICE_SUBGROUP_PROPERTIES };
	vk::VkPhysicalDeviceProperties2 p2 = { .sType = vk::VkStructureType.PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &sg };
	api.getPhysicalDeviceProperties2(self.pd, &p2);
	self.subgroup_size = sg.subgroupSize;
	self.device_name[..] = p2.properties.deviceName[..];

	api.getPhysicalDeviceMemoryProperties(self.pd, &self.mem_props);
	for (uint h = 0; h < self.mem_props.memoryHeapCount; h++)
	{
		vk::VkMemoryHeap* heap = &self.mem_props.memoryHeaps[h];
		if (heap.flags & (uint)vk::VkMemoryHeapFlagBits.DEVICE_LOCAL_BIT) self.vram_bytes = max(self.vram_bytes, heap.size);
	}

	uint qcount;
	api.getPhysicalDeviceQueueFamilyProperties(self.pd, &qcount, null);
	vk::VkQueueFamilyProperties[32] qprops;
	if (qcount > 32) qcount = 32;
	api.getPhysicalDeviceQueueFamilyProperties(self.pd, &qcount, &qprops);
	uint compute_bit = (uint)vk::VkQueueFlagBits.COMPUTE_BIT;
	uint graphics_bit = (uint)vk::VkQueueFlagBits.GRAPHICS_BIT;
	int family = -1;
	// a compute-only family (async compute) keeps out of the way of Raven's drawing
	for (uint i = 0; i < qcount; i++)
	{
		if ((qprops[i].queueFlags & compute_bit) && !(qprops[i].queueFlags & graphics_bit)) { family = (int)i; break; }
	}
	if (family < 0)
	{
		for (uint i = 0; i < qcount; i++)
		{
			if (qprops[i].queueFlags & compute_bit) { family = (int)i; break; }
		}
	}
	if (family < 0) return NO_DEVICE~;
	self.queue_family = (uint)family;

	VkPhysicalDeviceCooperativeMatrixFeaturesKHR coop = {
		.sType = STRUCTURE_TYPE_PHYSICAL_DEVICE_COOPERATIVE_MATRIX_FEATURES_KHR,
		.cooperativeMatrix = vk::VK_TRUE,
	};
	vk::VkPhysicalDeviceVulkan13Features f13 = {
		.sType = vk::VkStructureType.PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
		.pNext = &coop,
		.maintenance4 = vk::VK_TRUE,
	};
	vk::VkPhysicalDeviceVulkan12Features f12 = {
		.sType = vk::VkStructureType.PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
		.pNext = &f13,
		.shaderFloat16 = vk::VK_TRUE,
		.scalarBlockLayout = vk::VK_TRUE,
		.bufferDeviceAddress = vk::VK_TRUE,
		.vulkanMemoryModel = vk::VK_TRUE,
		.vulkanMemoryModelDeviceScope = vk::VK_TRUE,
	};
	vk::VkPhysicalDeviceVulkan11Features f11 = {
		.sType = vk::VkStructureType.PHYSICAL_DEVICE_VULKAN_1_1_FEATURES,
		.pNext = &f12,
		.storageBuffer16BitAccess = vk::VK_TRUE,
	};
	vk::VkPhysicalDeviceFeatures2 f2 = { .sType = vk::VkStructureType.PHYSICAL_DEVICE_FEATURES_2, .pNext = &f11 };
	f2.features.shaderInt64 = vk::VK_TRUE;
	f2.features.shaderInt16 = vk::VK_TRUE;

	float priority = 1.0f;
	vk::VkDeviceQueueCreateInfo qci = {
		.sType = vk::VkStructureType.DEVICE_QUEUE_CREATE_INFO,
		.queueFamilyIndex = self.queue_family,
		.queueCount = 1,
		.pQueuePriorities = &priority,
	};
	ZString[1] exts = { COOPMAT_EXTENSION };
	vk::VkDeviceCreateInfo dci = {
		.sType = vk::VkStructureType.DEVICE_CREATE_INFO,
		.pNext = &f2,
		.queueCreateInfoCount = 1,
		.pQueueCreateInfos = &qci,
		.enabledExtensionCount = 1,
		// the library declares this char** field as ZString
		.ppEnabledExtensionNames = (ZString)(void*)&exts,
	};
	check(api.createDevice(self.pd, &dci, null, &self.device), "vkCreateDevice")!;
	api.getDeviceQueue(self.device, self.queue_family, 0, &self.queue);

	vk::VkCommandPoolCreateInfo cpi = {
		.sType = vk::VkStructureType.COMMAND_POOL_CREATE_INFO,
		.flags = (uint)vk::VkCommandPoolCreateFlagBits.RESET_COMMAND_BUFFER_BIT,
		.queueFamilyIndex = self.queue_family,
	};
	check(api.createCommandPool(self.device, &cpi, null, &self.pool), "vkCreateCommandPool")!;

	vk::VkPushConstantRange range = { .stageFlags = STAGE_COMPUTE, .offset = 0, .size = PUSH_CONSTANT_SIZE };
	vk::VkPipelineLayoutCreateInfo lci = {
		.sType = vk::VkStructureType.PIPELINE_LAYOUT_CREATE_INFO,
		.pushConstantRangeCount = 1,
		.pPushConstantRanges = &range,
	};
	check(api.createPipelineLayout(self.device, &lci, null, &self.layout), "vkCreatePipelineLayout")!;

	self.setup_cmd = self.alloc_command_buffer()!;
	self.setup_fence = self.create_fence()!;
	@pool()
	{
		diagnostics::log_info(string::tformat("upscale: %s, subgroup %d, %d MB VRAM, fp16 accumulate %s, fp32 accumulate %s",
			self.name(), self.subgroup_size, (long)(self.vram_bytes >> 20), self.f16_accumulate, self.f32_accumulate));
	};
}

fn void Context.free(&self)
{
	if (self.device)
	{
		api.deviceWaitIdle(self.device);
		if (self.setup_fence) api.destroyFence(self.device, self.setup_fence, null);
		if (self.layout) api.destroyPipelineLayout(self.device, self.layout, null);
		if (self.pool) api.destroyCommandPool(self.device, self.pool, null);
		api.destroyDevice(self.device, null);
	}
	if (self.instance) api.destroyInstance(self.instance, null);
	*self = {};
}

fn CoopSupport query_coop(PfnGetCoopMatrixProperties get_coop, vk::VkPhysicalDevice pd)
{
	CoopSupport sup;
	uint n;
	if (get_coop(pd, &n, null) != vk::VkResult.SUCCESS || n == 0) return sup;
	if (n > 64) n = 64;
	VkCooperativeMatrixPropertiesKHR[64] props;
	for (uint i = 0; i < n; i++) props[i].sType = STRUCTURE_TYPE_COOPERATIVE_MATRIX_PROPERTIES_KHR;
	get_coop(pd, &n, &props);
	for (uint i = 0; i < n; i++)
	{
		VkCooperativeMatrixPropertiesKHR* p = &props[i];
		if (p.mSize != 16 || p.nSize != 16 || p.kSize != 16) continue;
		if (p.scope != VkScopeKHR.SUBGROUP) continue;
		if (p.aType != VkComponentTypeKHR.FLOAT16 || p.bType != VkComponentTypeKHR.FLOAT16) continue;
		if (p.cType == VkComponentTypeKHR.FLOAT16 && p.resultType == VkComponentTypeKHR.FLOAT16) sup.f16 = true;
		if (p.cType == VkComponentTypeKHR.FLOAT32 && p.resultType == VkComponentTypeKHR.FLOAT32) sup.f32 = true;
	}
	return sup;
}

fn uint? Context.find_memory_type(&self, uint type_bits, MemKind kind)
{
	uint[3] wanted;
	sz wanted_count;
	switch (kind)
	{
		case DEVICE:
			wanted = { MEM_DEVICE_LOCAL, 0, 0 };
			wanted_count = 1;
		case HOST_UPLOAD:
			wanted = { MEM_HOST_VISIBLE | MEM_HOST_COHERENT, 0, 0 };
			wanted_count = 1;
		case HOST_READBACK:
			wanted = { MEM_HOST_VISIBLE | MEM_HOST_COHERENT | MEM_HOST_CACHED, MEM_HOST_VISIBLE | MEM_HOST_COHERENT, 0 };
			wanted_count = 2;
	}
	for (sz w = 0; w < wanted_count; w++)
	{
		for (uint i = 0; i < self.mem_props.memoryTypeCount; i++)
		{
			if (!(type_bits & (1u << i))) continue;
			uint flags = self.mem_props.memoryTypes[i].propertyFlags;
			// keep host memory out of VRAM (small BAR) for host kinds
			if (kind != DEVICE && (flags & MEM_DEVICE_LOCAL)) continue;
			if ((flags & wanted[w]) == wanted[w]) return i;
		}
	}
	return NO_MEMORY_TYPE~;
}

fn GpuBuffer? Context.create_buffer(&self, sz size, MemKind kind)
{
	GpuBuffer b = { .size = size };
	vk::VkBufferCreateInfo bci = {
		.sType = vk::VkStructureType.BUFFER_CREATE_INFO,
		.size = (ulong)size,
		.usage = (uint)vk::VkBufferUsageFlagBits.STORAGE_BUFFER_BIT
			| (uint)vk::VkBufferUsageFlagBits.SHADER_DEVICE_ADDRESS_BIT
			| (uint)vk::VkBufferUsageFlagBits.TRANSFER_DST_BIT
			| (uint)vk::VkBufferUsageFlagBits.TRANSFER_SRC_BIT,
		.sharingMode = vk::VkSharingMode.EXCLUSIVE,
	};
	check(api.createBuffer(self.device, &bci, null, &b.buffer), "vkCreateBuffer")!;
	vk::VkMemoryRequirements req;
	api.getBufferMemoryRequirements(self.device, b.buffer, &req);
	uint? type = self.find_memory_type(req.memoryTypeBits, kind);
	if (catch err = type)
	{
		api.destroyBuffer(self.device, b.buffer, null);
		return err~;
	}
	vk::VkMemoryAllocateFlagsInfo flags = {
		.sType = vk::VkStructureType.MEMORY_ALLOCATE_FLAGS_INFO,
		.flags = (uint)vk::VkMemoryAllocateFlagBits.DEVICE_ADDRESS_BIT,
	};
	vk::VkMemoryAllocateInfo mai = {
		.sType = vk::VkStructureType.MEMORY_ALLOCATE_INFO,
		.pNext = &flags,
		.allocationSize = req.size,
		.memoryTypeIndex = type,
	};
	if (catch err = check(api.allocateMemory(self.device, &mai, null, &b.memory), "vkAllocateMemory"))
	{
		api.destroyBuffer(self.device, b.buffer, null);
		return err~;
	}
	api.bindBufferMemory(self.device, b.buffer, b.memory, 0);
	vk::VkBufferDeviceAddressInfo bdai = { .sType = vk::VkStructureType.BUFFER_DEVICE_ADDRESS_INFO, .buffer = b.buffer };
	b.addr = api.getBufferDeviceAddress(self.device, &bdai);
	if (kind != DEVICE)
	{
		if (catch err = check(api.mapMemory(self.device, b.memory, 0, (ulong)size, 0, &b.mapped), "vkMapMemory"))
		{
			self.destroy_buffer(&b);
			return err~;
		}
	}
	return b;
}

fn void Context.destroy_buffer(&self, GpuBuffer* b)
{
	if (b.buffer) api.destroyBuffer(self.device, b.buffer, null);
	if (b.memory) api.freeMemory(self.device, b.memory, null);
	*b = {};
}

<* Copies host data into a device local buffer through a temporary staging buffer. *>
fn void? Context.upload(&self, GpuBuffer* dst, char[] data)
{
	GpuBuffer staging = self.create_buffer(data.len, HOST_UPLOAD)!;
	defer self.destroy_buffer(&staging);
	mem::copy(staging.mapped, data.ptr, data.len);
	self.begin(self.setup_cmd)!;
	vk::VkBufferCopy region = { .size = (ulong)data.len };
	api.cmdCopyBuffer(self.setup_cmd, staging.buffer, dst.buffer, 1, &region);
	self.end(self.setup_cmd)!;
	self.submit_wait(self.setup_cmd, self.setup_fence)!;
}

<* Fills buffers with zeros (the borders of activation tensors must stay zero). *>
fn void? Context.zero(&self, GpuBuffer*[] buffers)
{
	self.begin(self.setup_cmd)!;
	foreach (b : buffers) api.cmdFillBuffer(self.setup_cmd, b.buffer, 0, vk::VK_WHOLE_SIZE, 0);
	self.end(self.setup_cmd)!;
	self.submit_wait(self.setup_cmd, self.setup_fence)!;
}

fn vk::VkPipeline? Context.create_pipeline(&self, char[] spirv, uint[] spec)
{
	vk::VkShaderModuleCreateInfo smi = {
		.sType = vk::VkStructureType.SHADER_MODULE_CREATE_INFO,
		.codeSize = spirv.len,
		.pCode = (uint*)spirv.ptr,
	};
	vk::VkShaderModule shader;
	check(api.createShaderModule(self.device, &smi, null, &shader), "vkCreateShaderModule")!;
	defer api.destroyShaderModule(self.device, shader, null);

	vk::VkSpecializationMapEntry[8] entries;
	for (uint i = 0; i < spec.len; i++) entries[i] = { .constantID = i, .offset = i * 4, .size = 4 };
	vk::VkSpecializationInfo si = {
		.mapEntryCount = (uint)spec.len,
		.pMapEntries = &entries,
		.dataSize = spec.len * 4,
		.pData = spec.ptr,
	};
	vk::VkComputePipelineCreateInfo cpci = {
		.sType = vk::VkStructureType.COMPUTE_PIPELINE_CREATE_INFO,
		.stage = {
			.sType = vk::VkStructureType.PIPELINE_SHADER_STAGE_CREATE_INFO,
			.stage = vk::VkShaderStageFlagBits.COMPUTE_BIT,
			.vkmodule = shader,
			.pName = "main",
			.pSpecializationInfo = spec.len ? &si : null,
		},
		.layout = self.layout,
		.basePipelineIndex = -1,
	};
	vk::VkPipeline pipeline;
	check(api.createComputePipelines(self.device, (vk::VkPipelineCache)0, 1, &cpci, null, &pipeline), "vkCreateComputePipelines")!;
	return pipeline;
}

fn void Context.destroy_pipeline(&self, vk::VkPipeline p)
{
	if (p) api.destroyPipeline(self.device, p, null);
}

fn vk::VkCommandBuffer? Context.alloc_command_buffer(&self)
{
	vk::VkCommandBufferAllocateInfo cai = {
		.sType = vk::VkStructureType.COMMAND_BUFFER_ALLOCATE_INFO,
		.commandPool = self.pool,
		.level = vk::VkCommandBufferLevel.PRIMARY,
		.commandBufferCount = 1,
	};
	vk::VkCommandBuffer cb;
	check(api.allocateCommandBuffers(self.device, &cai, &cb), "vkAllocateCommandBuffers")!;
	return cb;
}

fn vk::VkFence? Context.create_fence(&self)
{
	vk::VkFenceCreateInfo fci = { .sType = vk::VkStructureType.FENCE_CREATE_INFO };
	vk::VkFence f;
	check(api.createFence(self.device, &fci, null, &f), "vkCreateFence")!;
	return f;
}

fn void Context.destroy_fence(&self, vk::VkFence f)
{
	if (f) api.destroyFence(self.device, f, null);
}

fn void? Context.begin(&self, vk::VkCommandBuffer cb)
{
	api.resetCommandBuffer(cb, 0);
	vk::VkCommandBufferBeginInfo bi = { .sType = vk::VkStructureType.COMMAND_BUFFER_BEGIN_INFO };
	check(api.beginCommandBuffer(cb, &bi), "vkBeginCommandBuffer")!;
}

fn void? Context.end(&self, vk::VkCommandBuffer cb)
{
	check(api.endCommandBuffer(cb), "vkEndCommandBuffer")!;
}

fn void? Context.submit(&self, vk::VkCommandBuffer cb, vk::VkFence fence)
{
	vk::VkSubmitInfo si = { .sType = vk::VkStructureType.SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cb };
	check(api.queueSubmit(self.queue, 1, &si, fence), "vkQueueSubmit")!;
}

fn void? Context.wait(&self, vk::VkFence fence)
{
	check(api.waitForFences(self.device, 1, &fence, vk::VK_TRUE, ~(ulong)0), "vkWaitForFences")!;
	api.resetFences(self.device, 1, &fence);
}

fn void? Context.submit_wait(&self, vk::VkCommandBuffer cb, vk::VkFence fence)
{
	self.submit(cb, fence)!;
	self.wait(fence)!;
}

<* Full memory barrier between compute dispatches (and host / transfer access). *>
fn void Context.barrier(&self, vk::VkCommandBuffer cb)
{
	vk::VkMemoryBarrier mb = {
		.sType = vk::VkStructureType.MEMORY_BARRIER,
		.srcAccessMask = (uint)vk::VkAccessFlagBits.SHADER_WRITE_BIT | (uint)vk::VkAccessFlagBits.SHADER_READ_BIT
			| (uint)vk::VkAccessFlagBits.TRANSFER_WRITE_BIT | (uint)vk::VkAccessFlagBits.HOST_WRITE_BIT,
		.dstAccessMask = (uint)vk::VkAccessFlagBits.SHADER_READ_BIT | (uint)vk::VkAccessFlagBits.SHADER_WRITE_BIT
			| (uint)vk::VkAccessFlagBits.HOST_READ_BIT | (uint)vk::VkAccessFlagBits.TRANSFER_READ_BIT,
	};
	api.cmdPipelineBarrier(cb, ALL_COMMANDS, ALL_COMMANDS, 0, 1, &mb, 0, null, 0, null);
}

fn void Context.dispatch(&self, vk::VkCommandBuffer cb, vk::VkPipeline p, void* push, uint push_size, uint gx, uint gy)
{
	api.cmdBindPipeline(cb, vk::VkPipelineBindPoint.COMPUTE, p);
	api.cmdPushConstants(cb, self.layout, STAGE_COMPUTE, 0, push_size, push);
	api.cmdDispatch(cb, gx, gy, 1);
}

// ---- fp16 conversion (round to nearest even, as scripts/convert_tuw.py writes them)

fn ushort f32_to_f16(float f)
{
	uint x = bitcast(f, uint);
	uint sign = (x >> 16) & 0x8000;
	int e = (int)((x >> 23) & 0xFF) - 127 + 15;
	uint mant = x & 0x7FFFFF;
	if (e <= 0)
	{
		if (e < -10) return (ushort)sign;
		mant |= 0x800000;
		uint shift = (uint)(14 - e);
		uint h = mant >> shift;
		uint rem = mant & ((1u << shift) - 1);
		uint mid = 1u << (shift - 1);
		if (rem > mid || (rem == mid && (h & 1))) h++;
		return (ushort)(sign | h);
	}
	if (e >= 31) return (ushort)(sign | 0x7C00);
	uint h = sign | ((uint)e << 10) | (mant >> 13);
	uint rem = mant & 0x1FFF;
	if (rem > 0x1000 || (rem == 0x1000 && (h & 1))) h++;
	return (ushort)h;
}

fn float f16_to_f32(ushort h)
{
	uint sign = (uint)(h & 0x8000) << 16;
	uint e = (h >> 10) & 0x1F;
	uint mant = h & 0x3FF;
	if (e == 0)
	{
		if (mant == 0) return bitcast(sign, float);
		// subnormal: normalise
		int shift = 0;
		while (!(mant & 0x400))
		{
			mant <<= 1;
			shift++;
		}
		mant &= 0x3FF;
		return bitcast(sign | ((uint)(127 - 15 - shift + 1) << 23) | (mant << 13), float);
	}
	if (e == 31) return bitcast(sign | 0x7F800000 | (mant << 13), float);
	return bitcast(sign | ((e - 15 + 127) << 23) | (mant << 13), float);
}
