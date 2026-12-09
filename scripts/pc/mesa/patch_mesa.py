#!/usr/bin/env python3
# Mesa に入れる ColorOS x86 (PC) 用の修正 (85_build_pc_mesa.sh が実行する)。何度実行しても同じ結果になる。
#   u_gralloc_cros_handle.c を足す: Android の画面のメモリ (minigbm) のバッファーの情報 (面の数・fd・行の幅・
#   オフセット・DRM の修飾子) を、バッファーのハンドルから直接読む。NDK でビルドした Mesa には IMapper で
#   問い合わせる道 (libui が要る) が無く、Android 16 の Cuttlefish の minigbm には CrOS の perform を受ける
#   gralloc0 のモジュールも無いため。無いと「推測」の道しか残らず、動画などの YUV のバッファーを扱えない
import shutil
import sys
from pathlib import Path

MARK = "ColorOS x86"
mesa, here = Path(sys.argv[1]), Path(sys.argv[2])
ug = mesa / "src/util/u_gralloc"


def edit(path, old, new):
    text = path.read_text()
    if MARK in text:
        print(f"  {path.name}: already patched")
        return
    if text.count(old) != 1:
        sys.exit(f"{path}: expected 1 match for:\n{old}")
    path.write_text(text.replace(old, new))
    print(f"  {path.name}: patched")


def edit_all(path, old, new, count):
    """old を count か所すべて new に置き換える (同じ形の箇所が複数あるとき)"""
    text = path.read_text()
    if MARK in text:
        print(f"  {path.name}: already patched")
        return
    if text.count(old) != count:
        sys.exit(f"{path}: expected {count} matches, found {text.count(old)}:\n{old}")
    path.write_text(text.replace(old, new))
    print(f"  {path.name}: patched ({count})")


def edit_tag(path, old, new, tag, count=1):
    """同じファイルに複数の修正を入れるとき用。tag (new の中にある目印) があれば済んでいるとみなす"""
    text = path.read_text()
    if tag in text:
        print(f"  {path.name}: already patched ({tag})")
        return
    if text.count(old) != count:
        sys.exit(f"{path}: expected {count} matches, found {text.count(old)}:\n{old}")
    path.write_text(text.replace(old, new))
    print(f"  {path.name}: patched ({tag})")


shutil.copyfile(here / "u_gralloc_cros_handle.c", ug / "u_gralloc_cros_handle.c")
edit(ug / "meson.build",
     "  'u_gralloc_cros_api.c',\n",
     "  'u_gralloc_cros_api.c',\n  'u_gralloc_cros_handle.c', # ColorOS x86\n")
edit(ug / "u_gralloc.h",
     "   U_GRALLOC_TYPE_FALLBACK,\n",
     "   U_GRALLOC_TYPE_CROS_HANDLE, /* ColorOS x86 */\n   U_GRALLOC_TYPE_FALLBACK,\n")
edit(ug / "u_gralloc_internal.h",
     "extern struct u_gralloc *u_gralloc_fallback_create(void);\n",
     "extern struct u_gralloc *u_gralloc_fallback_create(void);\n"
     "/* ColorOS x86: minigbm buffer handles read directly */\n"
     "extern struct u_gralloc *u_gralloc_cros_handle_create(void);\n")
edit(ug / "u_gralloc.c",
     "   {.type = U_GRALLOC_TYPE_LIBDRM, .create = u_gralloc_libdrm_create},\n",
     "   /* ColorOS x86: before libdrm/qcom/fallback, which would guess */\n"
     "   {.type = U_GRALLOC_TYPE_CROS_HANDLE, .create = u_gralloc_cros_handle_create},\n"
     "   {.type = U_GRALLOC_TYPE_LIBDRM, .create = u_gralloc_libdrm_create},\n")

# VMware・VirtualBox (svga): 画面に出せる形式 (display target) の一覧に RGBA (R8G8B8A8_UNORM) を足す。
# 一覧は X11 などの BGRA 向けで、RGBA は sRGB 版しか無い。Android の画面のバッファは RGBA なので、そのままでは
# アプリ (HWUI) がふつうの (リニアの) 描画面を作れず (EGL_BAD_MATCH)、描画スレッドが落ちる。
# カーネル (patch_kernel.py) も dumb buffer を RGBA の面にしているので、RGBA の面に描いてそのまま画面に出せる
edit_all(mesa / "src/gallium/drivers/svga/svga_format.c",
         "      case SVGA3D_R8G8B8A8_UNORM_SRGB:\n"
         "         break;\n",
         "      case SVGA3D_R8G8B8A8_UNORM_SRGB:\n"
         "      case SVGA3D_R8G8B8A8_UNORM: /* ColorOS x86: Android's RGBA window buffers */\n"
         "         break;\n",
         2)

# VMware・VirtualBox (svga): 取り込めないバッファーの代わりのテクスチャ (2026-11-29)。
# svga は、バッファーの途中 (オフセット) から始まる面 (動画の YUV バッファーの U・V の面) も、8 ビットの dumb buffer
# (vmwgfx では P8 の面) を R8 として読むことも、取り込めない。取り込みに失敗すると SurfaceFlinger が
# 「Failed to create a valid texture」で落ち (動画を再生するアプリを開くと画面全体が再起動する)、YouTube Music などが開けなかった。
# 失敗したら同じ大きさのふつうのテクスチャを作り、バッファーのメモリ (dma-buf を mmap) から写す。写すのは EGLImage を
# テクスチャに結び付けるたび (glEGLImageTargetTexture2DOES)。Skia は使う前に毎回結び付け直すので、絵はバッファーに追いつく
CX_SHADOW = r'''
/*
 * ColorOS x86 (PC): VMware's svga cannot import a buffer at an offset (the U and V planes of YUV
 * video buffers) or an 8-bit dumb buffer as R8 (vmwgfx makes it a P8 surface). The import then
 * failed and SurfaceFlinger aborted ("Failed to create a valid texture") when an app played video.
 * Stand in with a texture of our own, filled from the buffer's memory (an mmap of the dma-buf)
 * each time the EGLImage is bound (st_get_egl_image calls dri_cx_shadow_refresh). Skia binds the
 * image again (glEGLImageTargetTexture2DOES) before every use, so the picture follows the buffer.
 */
#include <errno.h>
#include <sys/mman.h>
#include <unistd.h>

static struct pipe_resource *
cx_shadow_plane(struct dri_screen *screen, struct dri_image *img,
                const struct pipe_resource *templ, const struct winsys_handle *wh)
{
   struct pipe_screen *pscreen = screen->base.screen;

   if (img->cx_nshadow >= ARRAY_SIZE(img->cx_shadow) || wh->type != WINSYS_HANDLE_TYPE_FD ||
       templ->target != PIPE_TEXTURE_2D || templ->width0 < 1 || templ->height0 < 1)
      return NULL;
   const struct util_format_description *desc = util_format_description(templ->format);
   if (!desc || desc->block.width != 1 || desc->block.height != 1 || desc->block.bits < 8 ||
       desc->block.bits % 8)
      return NULL;
   const unsigned row = templ->width0 * (desc->block.bits / 8);
   const unsigned stride = wh->stride ? wh->stride : row;
   const int fd = (int)wh->handle;
   const off_t size = lseek(fd, 0, SEEK_END);
   lseek(fd, 0, SEEK_SET);
   if (stride < row || size <= 0 ||
       (uint64_t)wh->offset + (uint64_t)stride * (templ->height0 - 1) + row > (uint64_t)size) {
      mesa_logw("ColorOS x86: cannot stand in for a %ux%u %s plane (offset %u, stride %u, size %lld)",
                templ->width0, templ->height0, util_format_short_name(templ->format), wh->offset,
                stride, (long long)size);
      return NULL;
   }
   void *map = mmap(NULL, (size_t)size, PROT_READ, MAP_SHARED, fd, 0);
   if (map == MAP_FAILED) {
      mesa_logw("ColorOS x86: cannot map a %ux%u %s buffer (errno %d)", templ->width0,
                templ->height0, util_format_short_name(templ->format), errno);
      return NULL;
   }
   struct pipe_resource t = *templ;
   t.bind = (t.bind & PIPE_BIND_RENDER_TARGET) | PIPE_BIND_SAMPLER_VIEW;
   struct pipe_resource *tex = pscreen->resource_create(pscreen, &t);
   if (!tex) {
      munmap(map, (size_t)size);
      return NULL;
   }
   img->cx_shadow[img->cx_nshadow].tex = tex;
   img->cx_shadow[img->cx_nshadow].map = map;
   img->cx_shadow[img->cx_nshadow].map_size = (size_t)size;
   img->cx_shadow[img->cx_nshadow].offset = wh->offset;
   img->cx_shadow[img->cx_nshadow].stride = stride;
   img->cx_nshadow++;
   static bool logged;
   if (!logged) {
      logged = true;
      mesa_logi("ColorOS x86: a buffer the GPU cannot import (%ux%u %s at offset %u) is copied into "
                "a texture each time it is used", templ->width0, templ->height0,
                util_format_short_name(templ->format), wh->offset);
   }
   return tex;
}

void
dri_cx_shadow_release(struct dri_image *img)
{
   for (unsigned i = 0; i < img->cx_nshadow; i++)
      munmap(img->cx_shadow[i].map, img->cx_shadow[i].map_size);
   img->cx_nshadow = 0;
}

void
dri_cx_shadow_refresh(void *data, struct pipe_context *pipe)
{
   struct dri_image *img = data;

   for (unsigned i = 0; i < img->cx_nshadow; i++) {
      struct pipe_resource *tex = img->cx_shadow[i].tex;
      struct pipe_box box = { 0 };
      box.width = tex->width0;
      box.height = tex->height0;
      box.depth = 1;
      pipe->texture_subdata(pipe, tex, 0, PIPE_MAP_WRITE | PIPE_MAP_DISCARD_WHOLE_RESOURCE, &box,
                            (const uint8_t *)img->cx_shadow[i].map + img->cx_shadow[i].offset,
                            img->cx_shadow[i].stride, 0);
   }
}

static struct dri_image *
dri_create_image_from_winsys('''

dri = mesa / "src/gallium/frontends/dri"
edit_tag(dri / "dri2.c",
         "\nstatic struct dri_image *\ndri_create_image_from_winsys(",
         CX_SHADOW, "cx_shadow_plane(struct dri_screen")
edit_tag(dri / "dri2.c",
         "      tex = pscreen->resource_from_handle(pscreen, &templ, &whandle[i], handle_usage);\n"
         "      if (!tex) {\n"
         "         pipe_resource_reference(&img->texture, NULL);\n"
         "         FREE(img);\n",
         "      tex = pscreen->resource_from_handle(pscreen, &templ, &whandle[i], handle_usage);\n"
         "      if (!tex) /* ColorOS x86: extra planes */\n"
         "         tex = cx_shadow_plane(screen, img, &templ, &whandle[i]);\n"
         "      if (!tex) {\n"
         "         pipe_resource_reference(&img->texture, NULL);\n"
         "         dri_cx_shadow_release(img);\n"
         "         FREE(img);\n",
         "ColorOS x86: extra planes")
edit_tag(dri / "dri2.c",
         "               handle_usage);\n"
         "      if (!tex) {\n"
         "         pipe_resource_reference(&img->texture, NULL);\n"
         "         FREE(img);\n",
         "               handle_usage);\n"
         "      if (!tex) /* ColorOS x86: format planes */\n"
         "         tex = cx_shadow_plane(screen, img, &templ,\n"
         "                               &whandle[use_lowered ? map->planes[i].buffer_index : i]);\n"
         "      if (!tex) {\n"
         "         pipe_resource_reference(&img->texture, NULL);\n"
         "         dri_cx_shadow_release(img);\n"
         "         FREE(img);\n",
         "ColorOS x86: format planes")
edit_tag(dri / "dri2.c",
         "         pipe_resource_reference(&tex, NULL);\n"
         "         FREE(img);\n",
         "         pipe_resource_reference(&tex, NULL);\n"
         "         dri_cx_shadow_release(img); /* ColorOS x86 */\n"
         "         FREE(img);\n",
         "dri_cx_shadow_release(img); /* ColorOS x86 */")
edit_tag(dri / "dri_screen.h",
         "   struct dri_screen *screen;\n};\n",
         "   struct dri_screen *screen;\n"
         "\n"
         "   /* ColorOS x86: planes the driver could not import, copied from the buffer on each bind */\n"
         "   unsigned cx_nshadow;\n"
         "   struct {\n"
         "      struct pipe_resource *tex; /* owned through the texture chain */\n"
         "      void *map;\n"
         "      size_t map_size;\n"
         "      unsigned offset, stride;\n"
         "   } cx_shadow[4];\n"
         "};\n"
         "\n"
         "void dri_cx_shadow_refresh(void *data, struct pipe_context *pipe); /* ColorOS x86 */\n"
         "void dri_cx_shadow_release(struct dri_image *img);\n",
         "cx_nshadow;")
edit_tag(dri / "dri_helpers.c",
         "   pipe_resource_reference(&img->texture, NULL);\n\n   if (img->in_fence_fd != -1)\n",
         "   pipe_resource_reference(&img->texture, NULL);\n"
         "   dri_cx_shadow_release(img); /* ColorOS x86 */\n\n"
         "   if (img->in_fence_fd != -1)\n",
         "dri_cx_shadow_release(img); /* ColorOS x86 */")
edit_tag(dri / "dri_screen.c",
         "   stimg->yuv_range = img->sample_range;\n",
         "   stimg->yuv_range = img->sample_range;\n"
         "   /* ColorOS x86: textures standing in for planes the driver could not import */\n"
         "   stimg->cx_refresh = img->cx_nshadow ? dri_cx_shadow_refresh : NULL;\n"
         "   stimg->cx_refresh_data = img;\n",
         "stimg->cx_refresh")
edit_tag(mesa / "src/gallium/include/frontend/api.h",
         "   bool imported_dmabuf;\n};\n",
         "   bool imported_dmabuf;\n"
         "\n"
         "   /* ColorOS x86: called on each bind to refresh textures copied from the image's buffer */\n"
         "   void (*cx_refresh)(void *data, struct pipe_context *pipe);\n"
         "   void *cx_refresh_data;\n"
         "};\n",
         "cx_refresh")
# VMware・VirtualBox (svga): RGBX (アルファの無い 8 ビットの RGB) の描画面 (2026-11-29)。svga の形式の表に R8G8B8X8 が無く、
# EGL の設定が RGBA と RGB565 しか無かった。GLSurfaceView の既定 (R8 G8 B8 A0) を選べず、CPU-Z などの OpenGL ES の
# アプリが「No config chosen」で落ちた。RGBA の面 (SVGA3D_R8G8B8A8_UNORM) をそのまま使う (アルファは GL の側で 1 として
# 扱われる: RGB の形式は読むときにアルファを 1 にし、合成の DST_ALPHA は ONE に直される)
edit_tag(mesa / "src/gallium/drivers/svga/svga_format.c",
         "   [ PIPE_FORMAT_R8G8B8A8_UNORM ] =        { SVGA3D_R8G8B8A8_UNORM,      SVGA3D_R8G8B8A8_UNORM,       SVGA3D_R8G8B8A8_UNORM,       TF_GEN_MIPS | TF_UAV },\n",
         "   [ PIPE_FORMAT_R8G8B8A8_UNORM ] =        { SVGA3D_R8G8B8A8_UNORM,      SVGA3D_R8G8B8A8_UNORM,       SVGA3D_R8G8B8A8_UNORM,       TF_GEN_MIPS | TF_UAV },\n"
         "   [ PIPE_FORMAT_R8G8B8X8_UNORM ] =        { SVGA3D_FORMAT_INVALID,      SVGA3D_R8G8B8A8_UNORM,       SVGA3D_R8G8B8A8_UNORM,       TF_GEN_MIPS }, /* ColorOS x86: RGBX window buffers */\n",
         "ColorOS x86: RGBX window buffers")
edit_tag(mesa / "src/gallium/include/frontend/api.h",
         "struct st_egl_image\n{\n",
         "struct pipe_context; /* ColorOS x86: for cx_refresh */\n\nstruct st_egl_image\n{\n",
         "struct pipe_context; /* ColorOS x86")
edit_tag(mesa / "src/mesa/state_tracker/st_cb_eglimage.c",
         "   ctx->Shared->HasExternallySharedImages = true;\n   return true;\n}\n",
         "   if (out->cx_refresh) /* ColorOS x86: copy the buffer into the texture standing in for it */\n"
         "      out->cx_refresh(out->cx_refresh_data, st->pipe);\n"
         "\n"
         "   ctx->Shared->HasExternallySharedImages = true;\n   return true;\n}\n",
         "ColorOS x86: copy the buffer")
