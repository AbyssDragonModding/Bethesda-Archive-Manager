<*
 VK_KHR_cooperative_matrix, the extension that reaches the tensor cores.
 lib/vulkan.c3l has the core API up to 1.3 but no extensions, so this is
 the one piece declared here, in the library's naming style (from TextureUp).
*>
module bam::upscale::gpu;
import vulkan;

const ZString COOPMAT_EXTENSION = "VK_KHR_cooperative_matrix";

const vk::VkStructureType STRUCTURE_TYPE_PHYSICAL_DEVICE_COOPERATIVE_MATRIX_FEATURES_KHR = (vk::VkStructureType)1000506000;
const vk::VkStructureType STRUCTURE_TYPE_COOPERATIVE_MATRIX_PROPERTIES_KHR = (vk::VkStructureType)1000506001;

constdef VkComponentTypeKHR : int
{
	FLOAT16 = 0,
	FLOAT32 = 1,
	FLOAT64 = 2,
	SINT8 = 3,
	SINT16 = 4,
	SINT32 = 5,
	SINT64 = 6,
	UINT8 = 7,
	UINT16 = 8,
	UINT32 = 9,
	UINT64 = 10,
}

constdef VkScopeKHR : int
{
	DEVICE = 1,
	WORKGROUP = 2,
	SUBGROUP = 3,
	QUEUE_FAMILY = 5,
}

struct VkPhysicalDeviceCooperativeMatrixFeaturesKHR
{
	vk::VkStructureType sType;
	void* pNext;
	vk::VkBool32 cooperativeMatrix;
	vk::VkBool32 cooperativeMatrixRobustBufferAccess;
}

struct VkCooperativeMatrixPropertiesKHR
{
	vk::VkStructureType sType;
	void* pNext;
	uint mSize;
	uint nSize;
	uint kSize;
	VkComponentTypeKHR aType;
	VkComponentTypeKHR bType;
	VkComponentTypeKHR cType;
	VkComponentTypeKHR resultType;
	vk::VkBool32 saturatingAccumulation;
	VkScopeKHR scope;
}

alias PfnGetCoopMatrixProperties = fn vk::VkResult(vk::VkPhysicalDevice, uint*, VkCooperativeMatrixPropertiesKHR*);

<* The extension's entry point (extensions are not exported by the loader library). *>
fn PfnGetCoopMatrixProperties load_coop_properties(vk::VkInstance instance)
{
	if (!gipa) return null;
	return (PfnGetCoopMatrixProperties)gipa(instance, "vkGetPhysicalDeviceCooperativeMatrixPropertiesKHR");
}
