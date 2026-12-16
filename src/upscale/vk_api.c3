<*
 The Vulkan functions the upscaler calls, loaded at run time from the
 system's Vulkan loader (vulkan-1.dll, libvulkan.so.1, libvulkan.1.dylib)
 instead of linked: BAM builds and starts without the Vulkan SDK, and a PC
 without Vulkan only loses the AI upscale. The types are lib/vulkan.c3l's.
 Generated from its declarations; keep the names as the library's.
*>
module bam::upscale::gpu;
import vulkan;

alias PfnCreateInstance = fn VkResult(VkInstanceCreateInfo* pCreateInfo, VkAllocationCallbacks* pAllocator, VkInstance* pInstance);
alias PfnDestroyInstance = fn void(VkInstance instance, VkAllocationCallbacks* pAllocator);
alias PfnEnumeratePhysicalDevices = fn VkResult(VkInstance instance, uint* pPhysicalDeviceCount, VkPhysicalDevice* pPhysicalDevices);
alias PfnGetPhysicalDeviceProperties = fn void(VkPhysicalDevice physicalDevice, VkPhysicalDeviceProperties* pProperties);
alias PfnGetPhysicalDeviceProperties2 = fn void(VkPhysicalDevice physicalDevice, VkPhysicalDeviceProperties2* pProperties);
alias PfnGetPhysicalDeviceMemoryProperties = fn void(VkPhysicalDevice physicalDevice, VkPhysicalDeviceMemoryProperties* pMemoryProperties);
alias PfnGetPhysicalDeviceQueueFamilyProperties = fn void(VkPhysicalDevice physicalDevice, uint* pQueueFamilyPropertyCount, VkQueueFamilyProperties* pQueueFamilyProperties);
alias PfnCreateDevice = fn VkResult(VkPhysicalDevice physicalDevice, VkDeviceCreateInfo* pCreateInfo, VkAllocationCallbacks* pAllocator, VkDevice* pDevice);
alias PfnEnumerateDeviceExtensionProperties = fn VkResult(VkPhysicalDevice physicalDevice, ZString pLayerName, uint* pPropertyCount, VkExtensionProperties* pProperties);
alias PfnDestroyDevice = fn void(VkDevice device, VkAllocationCallbacks* pAllocator);
alias PfnGetDeviceQueue = fn void(VkDevice device, uint queueFamilyIndex, uint queueIndex, VkQueue* pQueue);
alias PfnCreateCommandPool = fn VkResult(VkDevice device, VkCommandPoolCreateInfo* pCreateInfo, VkAllocationCallbacks* pAllocator, VkCommandPool* pCommandPool);
alias PfnDestroyCommandPool = fn void(VkDevice device, VkCommandPool commandPool, VkAllocationCallbacks* pAllocator);
alias PfnCreatePipelineLayout = fn VkResult(VkDevice device, VkPipelineLayoutCreateInfo* pCreateInfo, VkAllocationCallbacks* pAllocator, VkPipelineLayout* pPipelineLayout);
alias PfnDestroyPipelineLayout = fn void(VkDevice device, VkPipelineLayout pipelineLayout, VkAllocationCallbacks* pAllocator);
alias PfnCreateBuffer = fn VkResult(VkDevice device, VkBufferCreateInfo* pCreateInfo, VkAllocationCallbacks* pAllocator, VkBuffer* pBuffer);
alias PfnDestroyBuffer = fn void(VkDevice device, VkBuffer buffer, VkAllocationCallbacks* pAllocator);
alias PfnGetBufferMemoryRequirements = fn void(VkDevice device, VkBuffer buffer, VkMemoryRequirements* pMemoryRequirements);
alias PfnAllocateMemory = fn VkResult(VkDevice device, VkMemoryAllocateInfo* pAllocateInfo, VkAllocationCallbacks* pAllocator, VkDeviceMemory* pMemory);
alias PfnFreeMemory = fn void(VkDevice device, VkDeviceMemory memory, VkAllocationCallbacks* pAllocator);
alias PfnBindBufferMemory = fn VkResult(VkDevice device, VkBuffer buffer, VkDeviceMemory memory, VkDeviceSize memoryOffset);
alias PfnGetBufferDeviceAddress = fn VkDeviceAddress(VkDevice device, VkBufferDeviceAddressInfo* pInfo);
alias PfnMapMemory = fn VkResult(VkDevice device, VkDeviceMemory memory, VkDeviceSize offset, VkDeviceSize size, VkMemoryMapFlags flags, void** ppData);
alias PfnCmdCopyBuffer = fn void(VkCommandBuffer commandBuffer, VkBuffer srcBuffer, VkBuffer dstBuffer, uint regionCount, VkBufferCopy* pRegions);
alias PfnCmdFillBuffer = fn void(VkCommandBuffer commandBuffer, VkBuffer dstBuffer, VkDeviceSize dstOffset, VkDeviceSize size, uint data);
alias PfnCreateShaderModule = fn VkResult(VkDevice device, VkShaderModuleCreateInfo* pCreateInfo, VkAllocationCallbacks* pAllocator, VkShaderModule* pShaderModule);
alias PfnDestroyShaderModule = fn void(VkDevice device, VkShaderModule shaderModule, VkAllocationCallbacks* pAllocator);
alias PfnCreateComputePipelines = fn VkResult(VkDevice device, VkPipelineCache pipelineCache, uint createInfoCount, VkComputePipelineCreateInfo* pCreateInfos, VkAllocationCallbacks* pAllocator, VkPipeline* pPipelines);
alias PfnDestroyPipeline = fn void(VkDevice device, VkPipeline pipeline, VkAllocationCallbacks* pAllocator);
alias PfnAllocateCommandBuffers = fn VkResult(VkDevice device, VkCommandBufferAllocateInfo* pAllocateInfo, VkCommandBuffer* pCommandBuffers);
alias PfnCreateFence = fn VkResult(VkDevice device, VkFenceCreateInfo* pCreateInfo, VkAllocationCallbacks* pAllocator, VkFence* pFence);
alias PfnDestroyFence = fn void(VkDevice device, VkFence fence, VkAllocationCallbacks* pAllocator);
alias PfnResetCommandBuffer = fn VkResult(VkCommandBuffer commandBuffer, VkCommandBufferResetFlags flags);
alias PfnBeginCommandBuffer = fn VkResult(VkCommandBuffer commandBuffer, VkCommandBufferBeginInfo* pBeginInfo);
alias PfnEndCommandBuffer = fn VkResult(VkCommandBuffer commandBuffer);
alias PfnQueueSubmit = fn VkResult(VkQueue queue, uint submitCount, VkSubmitInfo* pSubmits, VkFence fence);
alias PfnWaitForFences = fn VkResult(VkDevice device, uint fenceCount, VkFence* pFences, VkBool32 waitAll, ulong timeout);
alias PfnResetFences = fn VkResult(VkDevice device, uint fenceCount, VkFence* pFences);
alias PfnCmdPipelineBarrier = fn void(VkCommandBuffer commandBuffer, VkPipelineStageFlags srcStageMask, VkPipelineStageFlags dstStageMask, VkDependencyFlags dependencyFlags, uint memoryBarrierCount, VkMemoryBarrier* pMemoryBarriers, uint bufferMemoryBarrierCount, VkBufferMemoryBarrier* pBufferMemoryBarriers, uint imageMemoryBarrierCount, VkImageMemoryBarrier* pImageMemoryBarriers);
alias PfnCmdBindPipeline = fn void(VkCommandBuffer commandBuffer, VkPipelineBindPoint pipelineBindPoint, VkPipeline pipeline);
alias PfnCmdPushConstants = fn void(VkCommandBuffer commandBuffer, VkPipelineLayout layout, VkShaderStageFlags stageFlags, uint offset, uint size, void* pValues);
alias PfnCmdDispatch = fn void(VkCommandBuffer commandBuffer, uint groupCountX, uint groupCountY, uint groupCountZ);
alias PfnDeviceWaitIdle = fn VkResult(VkDevice device);

struct VkApi
{
	PfnCreateInstance createInstance;
	PfnDestroyInstance destroyInstance;
	PfnEnumeratePhysicalDevices enumeratePhysicalDevices;
	PfnGetPhysicalDeviceProperties getPhysicalDeviceProperties;
	PfnGetPhysicalDeviceProperties2 getPhysicalDeviceProperties2;
	PfnGetPhysicalDeviceMemoryProperties getPhysicalDeviceMemoryProperties;
	PfnGetPhysicalDeviceQueueFamilyProperties getPhysicalDeviceQueueFamilyProperties;
	PfnCreateDevice createDevice;
	PfnEnumerateDeviceExtensionProperties enumerateDeviceExtensionProperties;
	PfnDestroyDevice destroyDevice;
	PfnGetDeviceQueue getDeviceQueue;
	PfnCreateCommandPool createCommandPool;
	PfnDestroyCommandPool destroyCommandPool;
	PfnCreatePipelineLayout createPipelineLayout;
	PfnDestroyPipelineLayout destroyPipelineLayout;
	PfnCreateBuffer createBuffer;
	PfnDestroyBuffer destroyBuffer;
	PfnGetBufferMemoryRequirements getBufferMemoryRequirements;
	PfnAllocateMemory allocateMemory;
	PfnFreeMemory freeMemory;
	PfnBindBufferMemory bindBufferMemory;
	PfnGetBufferDeviceAddress getBufferDeviceAddress;
	PfnMapMemory mapMemory;
	PfnCmdCopyBuffer cmdCopyBuffer;
	PfnCmdFillBuffer cmdFillBuffer;
	PfnCreateShaderModule createShaderModule;
	PfnDestroyShaderModule destroyShaderModule;
	PfnCreateComputePipelines createComputePipelines;
	PfnDestroyPipeline destroyPipeline;
	PfnAllocateCommandBuffers allocateCommandBuffers;
	PfnCreateFence createFence;
	PfnDestroyFence destroyFence;
	PfnResetCommandBuffer resetCommandBuffer;
	PfnBeginCommandBuffer beginCommandBuffer;
	PfnEndCommandBuffer endCommandBuffer;
	PfnQueueSubmit queueSubmit;
	PfnWaitForFences waitForFences;
	PfnResetFences resetFences;
	PfnCmdPipelineBarrier cmdPipelineBarrier;
	PfnCmdBindPipeline cmdBindPipeline;
	PfnCmdPushConstants cmdPushConstants;
	PfnCmdDispatch cmdDispatch;
	PfnDeviceWaitIdle deviceWaitIdle;
}

<* Loads every entry point of VkApi through vkGetInstanceProcAddr (`instance` 0: only createInstance). *>
fn bool VkApi.load(&self, GetInstanceProcAddr gipa, VkInstance instance)
{
	if (instance == (VkInstance)0)
	{
		self.createInstance = (PfnCreateInstance)gipa((VkInstance)0, "vkCreateInstance");
		return self.createInstance != null;
	}
	self.destroyInstance = (PfnDestroyInstance)gipa(instance, "vkDestroyInstance");
	if (!self.destroyInstance) return false;
	self.enumeratePhysicalDevices = (PfnEnumeratePhysicalDevices)gipa(instance, "vkEnumeratePhysicalDevices");
	if (!self.enumeratePhysicalDevices) return false;
	self.getPhysicalDeviceProperties = (PfnGetPhysicalDeviceProperties)gipa(instance, "vkGetPhysicalDeviceProperties");
	if (!self.getPhysicalDeviceProperties) return false;
	self.getPhysicalDeviceProperties2 = (PfnGetPhysicalDeviceProperties2)gipa(instance, "vkGetPhysicalDeviceProperties2");
	if (!self.getPhysicalDeviceProperties2) return false;
	self.getPhysicalDeviceMemoryProperties = (PfnGetPhysicalDeviceMemoryProperties)gipa(instance, "vkGetPhysicalDeviceMemoryProperties");
	if (!self.getPhysicalDeviceMemoryProperties) return false;
	self.getPhysicalDeviceQueueFamilyProperties = (PfnGetPhysicalDeviceQueueFamilyProperties)gipa(instance, "vkGetPhysicalDeviceQueueFamilyProperties");
	if (!self.getPhysicalDeviceQueueFamilyProperties) return false;
	self.createDevice = (PfnCreateDevice)gipa(instance, "vkCreateDevice");
	if (!self.createDevice) return false;
	self.enumerateDeviceExtensionProperties = (PfnEnumerateDeviceExtensionProperties)gipa(instance, "vkEnumerateDeviceExtensionProperties");
	if (!self.enumerateDeviceExtensionProperties) return false;
	self.destroyDevice = (PfnDestroyDevice)gipa(instance, "vkDestroyDevice");
	if (!self.destroyDevice) return false;
	self.getDeviceQueue = (PfnGetDeviceQueue)gipa(instance, "vkGetDeviceQueue");
	if (!self.getDeviceQueue) return false;
	self.createCommandPool = (PfnCreateCommandPool)gipa(instance, "vkCreateCommandPool");
	if (!self.createCommandPool) return false;
	self.destroyCommandPool = (PfnDestroyCommandPool)gipa(instance, "vkDestroyCommandPool");
	if (!self.destroyCommandPool) return false;
	self.createPipelineLayout = (PfnCreatePipelineLayout)gipa(instance, "vkCreatePipelineLayout");
	if (!self.createPipelineLayout) return false;
	self.destroyPipelineLayout = (PfnDestroyPipelineLayout)gipa(instance, "vkDestroyPipelineLayout");
	if (!self.destroyPipelineLayout) return false;
	self.createBuffer = (PfnCreateBuffer)gipa(instance, "vkCreateBuffer");
	if (!self.createBuffer) return false;
	self.destroyBuffer = (PfnDestroyBuffer)gipa(instance, "vkDestroyBuffer");
	if (!self.destroyBuffer) return false;
	self.getBufferMemoryRequirements = (PfnGetBufferMemoryRequirements)gipa(instance, "vkGetBufferMemoryRequirements");
	if (!self.getBufferMemoryRequirements) return false;
	self.allocateMemory = (PfnAllocateMemory)gipa(instance, "vkAllocateMemory");
	if (!self.allocateMemory) return false;
	self.freeMemory = (PfnFreeMemory)gipa(instance, "vkFreeMemory");
	if (!self.freeMemory) return false;
	self.bindBufferMemory = (PfnBindBufferMemory)gipa(instance, "vkBindBufferMemory");
	if (!self.bindBufferMemory) return false;
	self.getBufferDeviceAddress = (PfnGetBufferDeviceAddress)gipa(instance, "vkGetBufferDeviceAddress");
	if (!self.getBufferDeviceAddress) return false;
	self.mapMemory = (PfnMapMemory)gipa(instance, "vkMapMemory");
	if (!self.mapMemory) return false;
	self.cmdCopyBuffer = (PfnCmdCopyBuffer)gipa(instance, "vkCmdCopyBuffer");
	if (!self.cmdCopyBuffer) return false;
	self.cmdFillBuffer = (PfnCmdFillBuffer)gipa(instance, "vkCmdFillBuffer");
	if (!self.cmdFillBuffer) return false;
	self.createShaderModule = (PfnCreateShaderModule)gipa(instance, "vkCreateShaderModule");
	if (!self.createShaderModule) return false;
	self.destroyShaderModule = (PfnDestroyShaderModule)gipa(instance, "vkDestroyShaderModule");
	if (!self.destroyShaderModule) return false;
	self.createComputePipelines = (PfnCreateComputePipelines)gipa(instance, "vkCreateComputePipelines");
	if (!self.createComputePipelines) return false;
	self.destroyPipeline = (PfnDestroyPipeline)gipa(instance, "vkDestroyPipeline");
	if (!self.destroyPipeline) return false;
	self.allocateCommandBuffers = (PfnAllocateCommandBuffers)gipa(instance, "vkAllocateCommandBuffers");
	if (!self.allocateCommandBuffers) return false;
	self.createFence = (PfnCreateFence)gipa(instance, "vkCreateFence");
	if (!self.createFence) return false;
	self.destroyFence = (PfnDestroyFence)gipa(instance, "vkDestroyFence");
	if (!self.destroyFence) return false;
	self.resetCommandBuffer = (PfnResetCommandBuffer)gipa(instance, "vkResetCommandBuffer");
	if (!self.resetCommandBuffer) return false;
	self.beginCommandBuffer = (PfnBeginCommandBuffer)gipa(instance, "vkBeginCommandBuffer");
	if (!self.beginCommandBuffer) return false;
	self.endCommandBuffer = (PfnEndCommandBuffer)gipa(instance, "vkEndCommandBuffer");
	if (!self.endCommandBuffer) return false;
	self.queueSubmit = (PfnQueueSubmit)gipa(instance, "vkQueueSubmit");
	if (!self.queueSubmit) return false;
	self.waitForFences = (PfnWaitForFences)gipa(instance, "vkWaitForFences");
	if (!self.waitForFences) return false;
	self.resetFences = (PfnResetFences)gipa(instance, "vkResetFences");
	if (!self.resetFences) return false;
	self.cmdPipelineBarrier = (PfnCmdPipelineBarrier)gipa(instance, "vkCmdPipelineBarrier");
	if (!self.cmdPipelineBarrier) return false;
	self.cmdBindPipeline = (PfnCmdBindPipeline)gipa(instance, "vkCmdBindPipeline");
	if (!self.cmdBindPipeline) return false;
	self.cmdPushConstants = (PfnCmdPushConstants)gipa(instance, "vkCmdPushConstants");
	if (!self.cmdPushConstants) return false;
	self.cmdDispatch = (PfnCmdDispatch)gipa(instance, "vkCmdDispatch");
	if (!self.cmdDispatch) return false;
	self.deviceWaitIdle = (PfnDeviceWaitIdle)gipa(instance, "vkDeviceWaitIdle");
	if (!self.deviceWaitIdle) return false;
	return true;
}
