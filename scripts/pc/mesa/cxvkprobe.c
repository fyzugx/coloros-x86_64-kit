/*
 * ColorOS x86 (PC): cxvkprobe checks, before Android is told to use it, that a Mesa Vulkan driver
 * (an Android Vulkan HAL module such as /vendor/lib64/hw/vulkan.radeon.so) works on this PC's GPU
 * with what Android's graphics needs: SurfaceFlinger and the apps draw through ANGLE or Vulkan,
 * which need Vulkan 1.1, swapchain images from gralloc (VK_ANDROID_native_buffer) and imported
 * Android hardware buffers (VK_ANDROID_external_memory_android_hardware_buffer).
 *
 *   cxvkprobe <vulkan.<name>.so> [<PCI address of the GPU, e.g. 0000:0c:00.0>]
 *
 * Prints one line. Exit status 0: "ok <device name> (Vulkan x.y.z, <vendor>:<device>)".
 * Exit status 1: "fail <reason>". Built with the NDK by 85_build_pc_mesa.sh and run at boot by
 * /odm/bin/coloros_x86_gpu.sh.
 *
 * SPDX-License-Identifier: MIT
 */
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <hardware/hardware.h>
#include <hardware/hwvulkan.h>
#include <vulkan/vulkan.h>

static const char *const required_extensions[] = {
   "VK_ANDROID_native_buffer",
   "VK_ANDROID_external_memory_android_hardware_buffer",
};

static int
has_extension(const VkExtensionProperties *exts, uint32_t count, const char *name)
{
   for (uint32_t i = 0; i < count; i++) {
      if (strcmp(exts[i].extensionName, name) == 0)
         return 1;
   }
   return 0;
}

int
main(int argc, char **argv)
{
   if (argc < 2) {
      fprintf(stderr, "usage: %s <vulkan.<name>.so> [<PCI address>]\n", argv[0]);
      return 2;
   }
   const char *want_pci = argc > 2 && argv[2][0] ? argv[2] : NULL;

   void *so = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
   if (!so) {
      printf("fail cannot load the driver: %s\n", dlerror());
      return 1;
   }
   const hwvulkan_module_t *module = dlsym(so, HAL_MODULE_INFO_SYM_AS_STR);
   if (!module || module->common.tag != HARDWARE_MODULE_TAG || !module->common.methods ||
       !module->common.methods->open) {
      printf("fail %s is not an Android Vulkan HAL module\n", argv[1]);
      return 1;
   }
   hwvulkan_device_t *hal = NULL;
   if (module->common.methods->open(&module->common, HWVULKAN_DEVICE_0,
                                    (hw_device_t **)&hal) != 0 || !hal) {
      printf("fail the driver's HAL device did not open\n");
      return 1;
   }

   const VkApplicationInfo app = {
      .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
      .pApplicationName = "cxvkprobe",
      .apiVersion = VK_API_VERSION_1_1,
   };
   const VkInstanceCreateInfo instance_info = {
      .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
      .pApplicationInfo = &app,
   };
   VkInstance instance;
   VkResult result = hal->CreateInstance(&instance_info, NULL, &instance);
   if (result != VK_SUCCESS) {
      printf("fail vkCreateInstance returned %d\n", result);
      return 1;
   }

#define GET(name) PFN_##name name = (PFN_##name)hal->GetInstanceProcAddr(instance, #name)
   GET(vkEnumeratePhysicalDevices);
   GET(vkGetPhysicalDeviceProperties);
   GET(vkGetPhysicalDeviceProperties2);
   GET(vkEnumerateDeviceExtensionProperties);
   GET(vkDestroyInstance);
#undef GET
   if (!vkEnumeratePhysicalDevices || !vkGetPhysicalDeviceProperties ||
       !vkEnumerateDeviceExtensionProperties) {
      printf("fail the driver is missing basic Vulkan functions\n");
      return 1;
   }

   uint32_t count = 0;
   result = vkEnumeratePhysicalDevices(instance, &count, NULL);
   if (result != VK_SUCCESS || count == 0) {
      printf("fail the driver found no GPU (result %d)\n", result);
      return 1;
   }
   VkPhysicalDevice devices[16];
   if (count > 16)
      count = 16;
   vkEnumeratePhysicalDevices(instance, &count, devices);

   static char why[512] = "no GPU matched";
   for (uint32_t i = 0; i < count; i++) {
      VkPhysicalDeviceProperties props;
      vkGetPhysicalDeviceProperties(devices[i], &props);

      uint32_t n = 0;
      vkEnumerateDeviceExtensionProperties(devices[i], NULL, &n, NULL);
      VkExtensionProperties *exts = calloc(n ? n : 1, sizeof(*exts));
      if (!exts) {
         printf("fail out of memory\n");
         return 1;
      }
      vkEnumerateDeviceExtensionProperties(devices[i], NULL, &n, exts);

      /* With several GPUs, use the one that shows the screen (when the driver can tell) */
      if (want_pci && vkGetPhysicalDeviceProperties2 && props.apiVersion >= VK_API_VERSION_1_1 &&
          has_extension(exts, n, "VK_EXT_pci_bus_info")) {
         VkPhysicalDevicePCIBusInfoPropertiesEXT pci = {
            .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PCI_BUS_INFO_PROPERTIES_EXT,
         };
         VkPhysicalDeviceProperties2 props2 = {
            .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2,
            .pNext = &pci,
         };
         vkGetPhysicalDeviceProperties2(devices[i], &props2);
         char addr[32];
         snprintf(addr, sizeof(addr), "%04x:%02x:%02x.%x", pci.pciDomain, pci.pciBus,
                  pci.pciDevice, pci.pciFunction);
         if (strcmp(addr, want_pci) != 0) {
            snprintf(why, sizeof(why), "%s is at %s, not %s", props.deviceName, addr, want_pci);
            free(exts);
            continue;
         }
      }

      const char *missing = NULL;
      for (size_t e = 0; e < sizeof(required_extensions) / sizeof(required_extensions[0]); e++) {
         if (!has_extension(exts, n, required_extensions[e]))
            missing = required_extensions[e];
      }
      free(exts);
      if (missing) {
         snprintf(why, sizeof(why), "%s has no %s", props.deviceName, missing);
         continue;
      }
      if (props.apiVersion < VK_API_VERSION_1_1) {
         snprintf(why, sizeof(why), "%s supports only Vulkan 1.0", props.deviceName);
         continue;
      }
      printf("ok %s (Vulkan %u.%u.%u, %04x:%04x)\n", props.deviceName,
             VK_API_VERSION_MAJOR(props.apiVersion), VK_API_VERSION_MINOR(props.apiVersion),
             VK_API_VERSION_PATCH(props.apiVersion), props.vendorID, props.deviceID);
      if (vkDestroyInstance)
         vkDestroyInstance(instance, NULL);
      return 0;
   }
   printf("fail %s\n", why);
   return 1;
}
