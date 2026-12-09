/*
 * ColorOS x86 (PC): read minigbm (cros_gralloc) buffer handles directly.
 *
 * Mesa built with the Android NDK has no IMapper path (that needs libui), and the minigbm of
 * Android 16 Cuttlefish ships no gralloc0 module for the CrOS "perform" API. The handle layout is
 * stable within a minigbm version, so parse it here: planes, fds, strides, offsets and the DRM
 * format modifier, including multi-planar YUV buffers that the fallback path cannot describe.
 *
 * Layout: external/minigbm cros_gralloc/cros_gralloc_handle.h (android16-release).
 *
 * SPDX-License-Identifier: MIT
 */

#include "u_gralloc_internal.h"

#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <cutils/native_handle.h>

#include "drm-uapi/drm_fourcc.h"
#include "util/log.h"

#define CROS_HANDLE_MAGIC 0xABCDDCBA
/* minigbm's own fourcc for HAL YV12 (Android's stride rules). Its CrOS API reports it as YVU420
 * (drv_get_standard_fourcc); without this Mesa did not know the format and video buffers failed */
#define CROS_DRM_FORMAT_YVU420_ANDROID fourcc_code('9', '9', '9', '7')
#define CROS_MAX_PLANES 4
#define CROS_MAX_FDS (CROS_MAX_PLANES + 1)

struct cros_handle {
   native_handle_t base; /* version, numFds, numInts */
   int32_t fds[CROS_MAX_FDS];
   uint32_t strides[CROS_MAX_PLANES];
   uint32_t offsets[CROS_MAX_PLANES];
   uint32_t sizes[CROS_MAX_PLANES];
   uint32_t id;
   uint32_t width;
   uint32_t height;
   uint32_t format; /* DRM fourcc */
   uint32_t tiling;
   uint64_t format_modifier;
   uint64_t use_flags;
   uint32_t magic;
   uint32_t pixel_stride;
   int32_t droid_format;
   int64_t usage;
   uint32_t num_planes;
   uint64_t reserved_region_size;
   uint64_t total_size;
} __attribute__((packed));

static const struct cros_handle *
to_cros_handle(const native_handle_t *nh)
{
   if (!nh || nh->numFds < 1 || nh->numInts < 0)
      return NULL;
   size_t avail = sizeof(native_handle_t) + (size_t)(nh->numFds + nh->numInts) * sizeof(int);
   if (avail < sizeof(struct cros_handle))
      return NULL;
   const struct cros_handle *h = (const struct cros_handle *)nh;
   if (h->magic != CROS_HANDLE_MAGIC || h->num_planes == 0 || h->num_planes > CROS_MAX_PLANES)
      return NULL;
   return h;
}

static int
cros_handle_get_buffer_info(struct u_gralloc *gralloc, struct u_gralloc_buffer_handle *hnd,
                            struct u_gralloc_buffer_basic_info *out)
{
   const struct cros_handle *h = to_cros_handle(hnd->handle);
   if (!h) {
      mesa_logw("u_gralloc_cros_handle: not a minigbm buffer handle");
      return -EINVAL;
   }

   memset(out, 0, sizeof(*out));
   out->drm_fourcc = h->format == CROS_DRM_FORMAT_YVU420_ANDROID ? DRM_FORMAT_YVU420 : h->format;
   out->modifier = h->format_modifier;
   out->num_planes = (int)h->num_planes;
   for (int i = 0; i < out->num_planes; i++) {
      /* one fd per plane; if fewer were passed, the planes share the first buffer */
      out->fds[i] = i < hnd->handle->numFds ? h->fds[i] : h->fds[0];
      out->offsets[i] = (int)h->offsets[i];
      out->strides[i] = (int)h->strides[i];
   }
   out->alloc_size = h->total_size;
   out->layer_count = 1;
   return 0;
}

static int
cros_handle_get_buffer_color_info(struct u_gralloc *gralloc, struct u_gralloc_buffer_handle *hnd,
                                  struct u_gralloc_buffer_color_info *out)
{
   /* minigbm keeps the dataspace in its metadata region, not in the handle: use the defaults the
    * CrOS API path uses when it cannot tell */
   *out = (struct u_gralloc_buffer_color_info){
      .yuv_color_space = __DRI_YUV_COLOR_SPACE_ITU_REC601,
      .sample_range = __DRI_YUV_NARROW_RANGE,
      .horizontal_siting = __DRI_YUV_CHROMA_SITING_0_5,
      .vertical_siting = __DRI_YUV_CHROMA_SITING_0_5,
   };
   return 0;
}

static int
cros_handle_get_front_rendering_usage(struct u_gralloc *gralloc, uint64_t *out_usage)
{
   return -ENOTSUP;
}

static int
cros_handle_destroy(struct u_gralloc *gralloc)
{
   free(gralloc);
   return 0;
}

struct u_gralloc *
u_gralloc_cros_handle_create(void)
{
   struct u_gralloc *gr = calloc(1, sizeof(*gr));
   if (!gr)
      return NULL;
   gr->ops.get_buffer_basic_info = cros_handle_get_buffer_info;
   gr->ops.get_buffer_color_info = cros_handle_get_buffer_color_info;
   gr->ops.get_front_rendering_usage = cros_handle_get_front_rendering_usage;
   gr->ops.destroy = cros_handle_destroy;
   mesa_logi("Using minigbm buffer handles directly (ColorOS x86)");
   return gr;
}
