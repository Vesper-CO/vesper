// Vesper: the Java engine's Vulkan, for Minecraft 26.3 and later (Mojang's Vulkan backend). The game makes its
// swapchain with preTransform = currentTransform, as on a desktop, where that is always "identity". On a phone in
// landscape, Android reports the display's 90 or 270 degree turn there, and a swapchain made with it tells the
// system its frames are already turned: the game showed up sideways and squeezed. This library stands in for
// libvulkan.so (LWJGL and SDL3 are pointed at it) and passes everything to it, except that it reports surfaces as
// unturned, at the window's own size, so the game draws upright and Android turns the frames for the screen.
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>

#include <android/log.h>
#include <vulkan/vulkan.h>

#define LOG(...) __android_log_print(ANDROID_LOG_INFO, "VesperVulkan", __VA_ARGS__)

static PFN_vkGetInstanceProcAddr real_gipa;
static PFN_vkGetPhysicalDeviceSurfaceCapabilitiesKHR real_caps;
static PFN_vkGetPhysicalDeviceSurfaceCapabilities2KHR real_caps2;
static pthread_once_t once = PTHREAD_ONCE_INIT;

static void load(void) {
    void *vk = dlopen("libvulkan.so", RTLD_NOW | RTLD_LOCAL);
    if (vk != NULL) real_gipa = (PFN_vkGetInstanceProcAddr) dlsym(vk, "vkGetInstanceProcAddr");
    if (real_gipa == NULL) LOG("Couldn't load the system's Vulkan: %s", dlerror());
    // Into the game's log (java-latest.log), for bug reports.
    printf("Vesper: Vulkan through Vesper's wrapper (%s)\n", real_gipa != NULL ? "ok" : "no system Vulkan");
    fflush(stdout);
}

static void upright(VkSurfaceCapabilitiesKHR *c) {
    const VkSurfaceTransformFlagsKHR turned = VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR | VK_SURFACE_TRANSFORM_ROTATE_270_BIT_KHR;
    static int told;
    if (c->currentTransform != VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR && !told) {
        told = 1;
        printf("Vesper: the screen is turned (Vulkan transform 0x%x); the game draws upright and Android turns it\n", c->currentTransform);
        fflush(stdout);
    }
    // Android gives the size in the screen's natural (portrait) orientation when it reports a turn.
    if ((c->currentTransform & turned) && c->currentExtent.width != 0xFFFFFFFFu) {
        uint32_t w = c->currentExtent.width;
        c->currentExtent.width = c->currentExtent.height;
        c->currentExtent.height = w;
    }
    c->currentTransform = VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
    c->supportedTransforms |= VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
}

static VKAPI_ATTR VkResult VKAPI_CALL caps(VkPhysicalDevice gpu, VkSurfaceKHR surface, VkSurfaceCapabilitiesKHR *out) {
    VkResult r = real_caps(gpu, surface, out);
    if (r == VK_SUCCESS && out != NULL) upright(out);
    return r;
}

static VKAPI_ATTR VkResult VKAPI_CALL caps2(VkPhysicalDevice gpu, const VkPhysicalDeviceSurfaceInfo2KHR *info, VkSurfaceCapabilities2KHR *out) {
    VkResult r = real_caps2(gpu, info, out);
    if (r == VK_SUCCESS && out != NULL) upright(&out->surfaceCapabilities);
    return r;
}

VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL vkGetInstanceProcAddr(VkInstance instance, const char *name) {
    pthread_once(&once, load);
    if (real_gipa == NULL || name == NULL) return NULL;
    if (strcmp(name, "vkGetInstanceProcAddr") == 0) return (PFN_vkVoidFunction) vkGetInstanceProcAddr;
    PFN_vkVoidFunction f = real_gipa(instance, name);
    if (f == NULL || instance == NULL) return f;
    if (strcmp(name, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR") == 0) {
        real_caps = (PFN_vkGetPhysicalDeviceSurfaceCapabilitiesKHR) f;
        return (PFN_vkVoidFunction) caps;
    }
    if (strcmp(name, "vkGetPhysicalDeviceSurfaceCapabilities2KHR") == 0) {
        real_caps2 = (PFN_vkGetPhysicalDeviceSurfaceCapabilities2KHR) f;
        return (PFN_vkVoidFunction) caps2;
    }
    return f;
}

// The global commands, for loaders that look them up by name rather than through vkGetInstanceProcAddr.
VKAPI_ATTR VkResult VKAPI_CALL vkEnumerateInstanceExtensionProperties(const char *layer, uint32_t *count, VkExtensionProperties *props) {
    PFN_vkEnumerateInstanceExtensionProperties f = (PFN_vkEnumerateInstanceExtensionProperties) vkGetInstanceProcAddr(NULL, "vkEnumerateInstanceExtensionProperties");
    return f ? f(layer, count, props) : VK_ERROR_INITIALIZATION_FAILED;
}

VKAPI_ATTR VkResult VKAPI_CALL vkEnumerateInstanceLayerProperties(uint32_t *count, VkLayerProperties *props) {
    PFN_vkEnumerateInstanceLayerProperties f = (PFN_vkEnumerateInstanceLayerProperties) vkGetInstanceProcAddr(NULL, "vkEnumerateInstanceLayerProperties");
    return f ? f(count, props) : VK_ERROR_INITIALIZATION_FAILED;
}

VKAPI_ATTR VkResult VKAPI_CALL vkEnumerateInstanceVersion(uint32_t *version) {
    PFN_vkEnumerateInstanceVersion f = (PFN_vkEnumerateInstanceVersion) vkGetInstanceProcAddr(NULL, "vkEnumerateInstanceVersion");
    if (f == NULL) { *version = VK_API_VERSION_1_0; return VK_SUCCESS; }
    return f(version);
}

VKAPI_ATTR VkResult VKAPI_CALL vkCreateInstance(const VkInstanceCreateInfo *info, const VkAllocationCallbacks *alloc, VkInstance *out) {
    PFN_vkCreateInstance f = (PFN_vkCreateInstance) vkGetInstanceProcAddr(NULL, "vkCreateInstance");
    return f ? f(info, alloc, out) : VK_ERROR_INITIALIZATION_FAILED;
}
