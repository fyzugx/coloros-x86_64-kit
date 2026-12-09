#!/usr/bin/env python3
# 実機の PC 用カーネルに入れる小さな修正 (80_build_pc_kernel.sh が実行する)。何度実行しても同じ結果になる。
# (2026-11-28 から、VMware・VirtualBox の仮想 GPU (vmwgfx) の修正も。下の「vmwgfx」)
#
# PC では画面を、ファームウェア (UEFI) が用意した画面の領域 (simpledrm) にそのまま描く。Android の部品との組み合わせで
# 2 か所だけ合わないので、カーネルの側で合わせる。
#   1. simpledrm の名前を "udl" と名乗らせ、画面の大きさから作った EDID (モニターの情報) を持たせる
#      Android の画面のメモリを確保する部品 (minigbm) は、名前を知っている表示の部品にしかメモリを確保しない。
#      simpledrm は知られていないが、"udl" (USB の画面アダプター) と同じ「ふつうのメモリを渡すだけ」の扱いで動く。
#      Android の画面の部品 (drm_hwcomposer) は EDID から画面の物理的な大きさを読み、無いと落ちる
#   2. Android が描いた RGBA / BGRA の画面をそのまま受け取れるようにする
#      ファームウェアの画面は XRGB8888 だけで、Android の画面 (RGBA8888) を渡すと受け付けない。
#      赤と青を入れ替えて写す (透明度は使わない)
import sys
from pathlib import Path

MARK = "ColorOS x86"


def edit(path, pairs):
    text = path.read_text()
    if MARK in text:
        print(f"  {path.name}: already patched")
        return
    for old, new in pairs:
        n = text.count(old)
        if n != 1:
            sys.exit(f"{path}: expected 1 match, found {n}:\n{old}")
        text = text.replace(old, new)
    path.write_text(text)
    print(f"  {path.name}: patched")


k = Path(sys.argv[1])

EDID_FUNC = r"""
/*
 * ColorOS x86: Android's display HAL (drm_hwcomposer) reads the screen's physical size from the
 * connector's EDID and crashes when there is none. Firmware framebuffers carry no EDID, so build a
 * minimal EDID 1.4 block from the framebuffer mode (one detailed timing, the size in mm, a name).
 */
static void simpledrm_update_edid(struct drm_connector *connector, const struct drm_display_mode *mode)
{
	static const u8 chroma[10] = { 0xee, 0x91, 0xa3, 0x54, 0x4c, 0x99, 0x26, 0x0f, 0x50, 0x54 };
	static const char name[] = "ColorOS x86";
	const struct drm_edid *drm_edid;
	unsigned int hblank = 160, hoff = 48, hsync = 32, vblank = 23, voff = 3, vsync = 6;
	unsigned int w = mode->hdisplay, h = mode->vdisplay;
	unsigned int wmm = mode->width_mm ? mode->width_mm : DRM_MODE_RES_MM(w, 96ul);
	unsigned int hmm = mode->height_mm ? mode->height_mm : DRM_MODE_RES_MM(h, 96ul);
	unsigned long clk = (unsigned long)(w + hblank) * (h + vblank) * 60 / 10000;
	u8 e[EDID_LENGTH] = { 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00 };
	u8 *d = e + 54, sum = 0;
	size_t i;

	e[8] = 0x0f; e[9] = 0x0f;			/* manufacturer "CXO" */
	e[10] = 0x01;					/* product code */
	e[17] = 36;					/* year 2026 */
	e[18] = 1; e[19] = 4;				/* EDID 1.4 */
	e[20] = 0xa0;					/* digital, 8 bits per color */
	e[21] = max(1u, wmm / 10); e[22] = max(1u, hmm / 10);
	e[23] = 120;					/* gamma 2.2 */
	e[24] = 0x06;					/* sRGB, preferred timing is native */
	memcpy(e + 25, chroma, sizeof(chroma));
	for (i = 38; i < 54; i++)
		e[i] = 0x01;				/* no standard timings */
	clk = min(clk, 65535ul);
	d[0] = clk & 0xff; d[1] = clk >> 8;
	d[2] = w & 0xff; d[3] = hblank & 0xff; d[4] = ((w >> 8) << 4) | (hblank >> 8);
	d[5] = h & 0xff; d[6] = vblank & 0xff; d[7] = ((h >> 8) << 4) | (vblank >> 8);
	d[8] = hoff; d[9] = hsync; d[10] = (voff << 4) | vsync; d[11] = 0;
	d[12] = wmm & 0xff; d[13] = hmm & 0xff; d[14] = ((wmm >> 8) << 4) | ((hmm >> 8) & 0xf);
	d[17] = 0x1e;					/* digital separate sync, +h +v */
	d = e + 72;					/* display product name */
	d[3] = 0xfc;
	memset(d + 5, 0x20, 13);
	memcpy(d + 5, name, sizeof(name) - 1);
	d[5 + sizeof(name) - 1] = 0x0a;
	e[90 + 3] = 0x10;				/* dummy descriptors */
	e[108 + 3] = 0x10;
	for (i = 0; i < EDID_LENGTH - 1; i++)
		sum += e[i];
	e[EDID_LENGTH - 1] = (u8)(0x100 - sum);

	drm_edid = drm_edid_alloc(e, sizeof(e));
	drm_edid_connector_update(connector, drm_edid);
	drm_edid_free(drm_edid);
}

static int simpledrm_connector_helper_get_modes(struct drm_connector *connector)
{
	struct simpledrm_device *sdev = simpledrm_device_of_dev(connector->dev);

	simpledrm_update_edid(connector, &sdev->mode);
	return drm_connector_helper_get_modes_fixed(connector, &sdev->mode);
}
"""

edit(k / "drivers/gpu/drm/tiny/simpledrm.c", [
    (
        '#define DRIVER_NAME\t"simpledrm"',
        '/*\n'
        ' * ColorOS x86: Android\'s gralloc (minigbm) only allocates on DRM drivers it knows by name.\n'
        ' * "udl" is one of its plain dumb-buffer drivers, which is exactly what simpledrm needs.\n'
        ' */\n'
        '#define DRIVER_NAME\t"udl"',
    ),
    (
        '#include <drm/drm_drv.h>\n',
        '#include <drm/drm_drv.h>\n#include <drm/drm_edid.h>\n',
    ),
    (
        # 描画専用の窓口 (render node) を作る。無いと minigbm が画面の窓口 (card0) を先に開いて画面の制御権 (DRM master) を
        # 持ってしまい、drm_hwcomposer が画面を出せない。ACK では dumb buffer を render node でも作れる
        '\t.driver_features\t= DRIVER_ATOMIC | DRIVER_GEM | DRIVER_MODESET,\n',
        '\t/* ColorOS x86: a render node keeps gralloc (minigbm) off the primary node, so the\n'
        '\t * display HAL can become DRM master (dumb buffers are allowed on render nodes in ACK) */\n'
        '\t.driver_features\t= DRIVER_ATOMIC | DRIVER_GEM | DRIVER_MODESET | DRIVER_RENDER,\n',
    ),
    (
        # drm_hwcomposer は内蔵 (eDP・LVDS・Virtual など) か外付け (HDMI・DP など) の接続だけを画面として数える。
        # 種類が Unknown のままだと画面なし (headless) として動き、そのまま落ちる。virtio-gpu と同じ Virtual にする
        '\tret = drm_connector_init(dev, connector, &simpledrm_connector_funcs,\n'
        '\t\t\t\t DRM_MODE_CONNECTOR_Unknown);\n',
        '\t/* ColorOS x86: drm_hwcomposer only drives internal (eDP, Virtual, ...) or external connectors */\n'
        '\tret = drm_connector_init(dev, connector, &simpledrm_connector_funcs,\n'
        '\t\t\t\t DRM_MODE_CONNECTOR_VIRTUAL);\n',
    ),
    (
        '\nstatic int simpledrm_connector_helper_get_modes(struct drm_connector *connector)\n'
        '{\n'
        '\tstruct simpledrm_device *sdev = simpledrm_device_of_dev(connector->dev);\n'
        '\n'
        '\treturn drm_connector_helper_get_modes_fixed(connector, &sdev->mode);\n'
        '}\n',
        EDID_FUNC,
    ),
])

edit(k / "drivers/gpu/drm/drm_format_helper.c", [
    (
        '\tuint32_t fb_format = fb->format->format;\n'
        '\n'
        '\tif (fb_format == dst_format) {\n',
        '\tuint32_t fb_format = fb->format->format;\n'
        '\n'
        '\t/*\n'
        '\t * ColorOS x86: Android renders RGBA8888 (ABGR8888) and BGRA8888 (ARGB8888) buffers.\n'
        '\t * The alpha channel is not used for scanout, and swapping red and blue is its own\n'
        '\t * inverse, so XBGR8888 -> XRGB8888 can reuse the XRGB8888 -> XBGR8888 helper.\n'
        '\t */\n'
        '\tif (fb_format == DRM_FORMAT_ARGB8888)\n'
        '\t\tfb_format = DRM_FORMAT_XRGB8888;\n'
        '\telse if (fb_format == DRM_FORMAT_ABGR8888)\n'
        '\t\tfb_format = DRM_FORMAT_XBGR8888;\n'
        '\tif (fb_format == DRM_FORMAT_XBGR8888 &&\n'
        '\t    (dst_format == DRM_FORMAT_XRGB8888 || dst_format == DRM_FORMAT_ARGB8888)) {\n'
        '\t\tdrm_fb_xrgb8888_to_xbgr8888(dst, dst_pitch, src, fb, clip, state);\n'
        '\t\treturn 0;\n'
        '\t}\n'
        '\n'
        '\tif (fb_format == dst_format) {\n',
    ),
    (
        '\tstatic const uint32_t extra_fourccs[] = {\n'
        '\t\tDRM_FORMAT_XRGB8888,\n'
        '\t};\n'
        '\tstatic const size_t extra_nfourccs = ARRAY_SIZE(extra_fourccs);\n',
        '\tstatic const uint32_t extra_fourccs_default[] = {\n'
        '\t\tDRM_FORMAT_XRGB8888,\n'
        '\t};\n'
        '\t/* ColorOS x86: on 32-bit framebuffers also accept Android\'s RGBA/BGRA (see drm_fb_blit) */\n'
        '\tstatic const uint32_t extra_fourccs_32bpp[] = {\n'
        '\t\tDRM_FORMAT_XRGB8888,\n'
        '\t\tDRM_FORMAT_ARGB8888,\n'
        '\t\tDRM_FORMAT_XBGR8888,\n'
        '\t\tDRM_FORMAT_ABGR8888,\n'
        '\t};\n'
        '\tconst bool native_32bpp = native_nfourccs > 0 &&\n'
        '\t\t(drm_fb_nonalpha_fourcc(native_fourccs[0]) == DRM_FORMAT_XRGB8888 ||\n'
        '\t\t drm_fb_nonalpha_fourcc(native_fourccs[0]) == DRM_FORMAT_XBGR8888);\n'
        '\tconst uint32_t *extra_fourccs = native_32bpp ? extra_fourccs_32bpp : extra_fourccs_default;\n'
        '\tconst size_t extra_nfourccs = native_32bpp ? ARRAY_SIZE(extra_fourccs_32bpp) :\n'
        '\t\t\t\t\t\t       ARRAY_SIZE(extra_fourccs_default);\n',
    ),
])

# ---------------------------------------------------------------- vmwgfx (VMware・VirtualBox の仮想 GPU。2026-11-28)
# Android の画面は RGBA の順 (DRM_FORMAT_ABGR8888) で描かれ、画面のメモリは minigbm が dumb buffer として確保する。
#   1. vmwgfx は 3D (DX) が使えるとき dumb buffer を BGRX の面 (surface) にするので、RGBA の面にする (Mesa の svga が
#      RGBA として描け、画面にもそのままの色で出る。RGBA の面は DX の画面 (screen target) に使える形式)
#   2. 主面 (primary plane) に ABGR8888・XBGR8888 を足す (drm_hwcomposer が SurfaceFlinger の RGBA の画面を出せるように)
#   3. simpledrm と同じく EDID を持たせる (drm_hwcomposer が画面の物理的な大きさを EDID から読む)
VMW_EDID_FUNC = r"""
/*
 * ColorOS x86: Android's display HAL (drm_hwcomposer) reads the screen's physical size from the
 * connector's EDID. Virtual displays carry none, so build a minimal EDID 1.4 block from the
 * preferred mode (one detailed timing, the size in mm at 96 dpi, a name).
 */
static void vmw_cx_update_edid(struct drm_connector *connector, const struct drm_display_mode *mode)
{
	static const u8 chroma[10] = { 0xee, 0x91, 0xa3, 0x54, 0x4c, 0x99, 0x26, 0x0f, 0x50, 0x54 };
	static const char name[] = "ColorOS x86";
	const struct drm_edid *drm_edid;
	unsigned int hblank = 160, hoff = 48, hsync = 32, vblank = 23, voff = 3, vsync = 6;
	unsigned int w = mode->hdisplay, h = mode->vdisplay;
	unsigned int wmm = DRM_MODE_RES_MM(w, 96ul), hmm = DRM_MODE_RES_MM(h, 96ul);
	unsigned long clk = (unsigned long)(w + hblank) * (h + vblank) * 60 / 10000;
	u8 e[EDID_LENGTH] = { 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00 };
	u8 *d = e + 54, sum = 0;
	size_t i;

	if (!w || !h)
		return;
	e[8] = 0x0f; e[9] = 0x0f;			/* manufacturer "CXO" */
	e[10] = 0x02;					/* product code */
	e[17] = 36;					/* year 2026 */
	e[18] = 1; e[19] = 4;				/* EDID 1.4 */
	e[20] = 0xa0;					/* digital, 8 bits per color */
	e[21] = max(1u, wmm / 10); e[22] = max(1u, hmm / 10);
	e[23] = 120;					/* gamma 2.2 */
	e[24] = 0x06;					/* sRGB, preferred timing is native */
	memcpy(e + 25, chroma, sizeof(chroma));
	for (i = 38; i < 54; i++)
		e[i] = 0x01;				/* no standard timings */
	clk = min(clk, 65535ul);
	d[0] = clk & 0xff; d[1] = clk >> 8;
	d[2] = w & 0xff; d[3] = hblank & 0xff; d[4] = ((w >> 8) << 4) | (hblank >> 8);
	d[5] = h & 0xff; d[6] = vblank & 0xff; d[7] = ((h >> 8) << 4) | (vblank >> 8);
	d[8] = hoff; d[9] = hsync; d[10] = (voff << 4) | vsync; d[11] = 0;
	d[12] = wmm & 0xff; d[13] = hmm & 0xff; d[14] = ((wmm >> 8) << 4) | ((hmm >> 8) & 0xf);
	d[17] = 0x1e;					/* digital separate sync, +h +v */
	d = e + 72;					/* display product name */
	d[3] = 0xfc;
	memset(d + 5, 0x20, 13);
	memcpy(d + 5, name, sizeof(name) - 1);
	d[5 + sizeof(name) - 1] = 0x0a;
	e[90 + 3] = 0x10;				/* dummy descriptors */
	e[108 + 3] = 0x10;
	for (i = 0; i < EDID_LENGTH - 1; i++)
		sum += e[i];
	e[EDID_LENGTH - 1] = (u8)(0x100 - sum);

	drm_edid = drm_edid_alloc(e, sizeof(e));
	drm_edid_connector_update(connector, drm_edid);
	drm_edid_free(drm_edid);
}

/**
 * vmw_connector_get_modes - implements drm_connector_helper_funcs.get_modes callback
"""

VMW = k / "drivers/gpu/drm/vmwgfx"
edit(VMW / "vmwgfx_kms.h", [
    (
        'static const uint32_t __maybe_unused vmw_primary_plane_formats[] = {\n'
        '\tDRM_FORMAT_XRGB8888,\n'
        '\tDRM_FORMAT_ARGB8888,\n'
        '\tDRM_FORMAT_RGB565,\n'
        '\tDRM_FORMAT_XRGB1555,\n'
        '};\n',
        'static const uint32_t __maybe_unused vmw_primary_plane_formats[] = {\n'
        '\tDRM_FORMAT_XRGB8888,\n'
        '\tDRM_FORMAT_ARGB8888,\n'
        '\tDRM_FORMAT_RGB565,\n'
        '\tDRM_FORMAT_XRGB1555,\n'
        '\t/* ColorOS x86: Android composes into RGBA buffers, which are R8G8B8A8 surfaces\n'
        '\t * (see vmw_format_bpp_to_svga) shown as R8G8B8A8 screen targets */\n'
        '\tDRM_FORMAT_ABGR8888,\n'
        '\tDRM_FORMAT_XBGR8888,\n'
        '};\n',
    ),
])
edit(VMW / "vmwgfx_surface.c", [
    (
        '\tcase 32: /* DRM_FORMAT_XRGB8888 */\n'
        '\t\tif (has_sm4_context(vmw))\n'
        '\t\t\treturn SVGA3D_B8G8R8X8_UNORM;\n',
        '\tcase 32: /* DRM_FORMAT_XRGB8888 */\n'
        '\t\t/*\n'
        '\t\t * ColorOS x86: dumb buffers are Android\'s graphics buffers (minigbm), which are\n'
        '\t\t * RGBA in memory. As R8G8B8A8 surfaces Mesa\'s svga driver renders to them and the\n'
        '\t\t * screen target shows them with the right colors.\n'
        '\t\t */\n'
        '\t\tif (has_sm4_context(vmw))\n'
        '\t\t\treturn SVGA3D_R8G8B8A8_UNORM;\n',
    ),
    (
        # 4. dumb buffer の面の参照数 (6.12 の不具合): 作った直後に面の「共有用の参照」を 0 にしてしまうので、ほかの
        #    プロセス (Mesa) が prime の fd から面を参照できない (dmesg に "User surface fd ... is null")。
        #    buffer が生きている間は参照を 1 つ持ち、buffer を解放するときに離す (vmw_cx_dumb_surface_put)
        '\t/*\n'
        '\t * Unset the user surface dtor since this in not actually exposed\n'
        '\t * to userspace. The suface is owned via the dumb_buffer\'s GEM handle\n'
        '\t */\n'
        '\tstruct vmw_user_surface *usurf = container_of(vbo->dumb_surface,\n'
        '\t\t\t\t\t\tstruct vmw_user_surface, srf);\n'
        '\tusurf->prime.base.refcount_release = NULL;\n',
        '\t/*\n'
        '\t * ColorOS x86: the buffer keeps the surface\'s base object alive (one reference, dropped by\n'
        '\t * vmw_cx_dumb_surface_put when the buffer goes away). Dropping it to zero here leaves a dead\n'
        '\t * base object, and other processes can then not reference the surface from the buffer\'s\n'
        '\t * prime fd (Mesa importing Android\'s gralloc buffers fails: "User surface fd ... is null").\n'
        '\t */\n'
        '\tstruct vmw_user_surface *usurf = container_of(vbo->dumb_surface,\n'
        '\t\t\t\t\t\tstruct vmw_user_surface, srf);\n'
        '\tkref_get(&usurf->prime.base.refcount);\n',
    ),
    (
        '\tWARN_ON(res && res->guest_memory_bo && res->guest_memory_bo->is_dumb);\n'
        '\n'
        '\tvmw_resource_unreference(&res);\n'
        '}\n',
        '\tWARN_ON(res && res->guest_memory_bo && res->guest_memory_bo->is_dumb);\n'
        '\n'
        '\tvmw_resource_unreference(&res);\n'
        '}\n'
        '\n'
        '/* ColorOS x86: drop a dumb buffer\'s reference to its surface (see vmw_dumb_create). The\n'
        ' * surface goes away with its base object, after the processes that imported it let go */\n'
        'void vmw_cx_dumb_surface_put(struct vmw_surface **psrf)\n'
        '{\n'
        '\tstruct vmw_user_surface *usurf = container_of(*psrf, struct vmw_user_surface, srf);\n'
        '\tstruct ttm_base_object *base = &usurf->prime.base;\n'
        '\n'
        '\t*psrf = NULL;\n'
        '\tttm_base_object_unref(&base);\n'
        '}\n',
    ),
])
# 5. 起動時の画面の大きさ: ファームウェアが 1024x768 のままにすることが多く (VMware の EFI)、vmwgfx はそれを
#    1280x800 に広げるだけ。VMware Tools が無いので後から大きくもならず、Android は最初の大きさのまま使うので、
#    screen target の上限に収まるなら 1920x1080 にする (VMware のウィンドウは仮想マシンの画面に合わせて拡大・縮小する)。
#    旧来の画面の上限 (SVGA_REG_MAX_WIDTH) は、一度 vmwgfx を使った仮想マシンでは小さくなる (VRAM 4 MB) ので使わない
edit(VMW / "vmwgfx_stdu.c", [
    (
        '\tstdu->base.pref_width  = dev_priv->initial_width;\n'
        '\tstdu->base.pref_height = dev_priv->initial_height;\n',
        '\tstdu->base.pref_width  = dev_priv->initial_width;\n'
        '\tstdu->base.pref_height = dev_priv->initial_height;\n'
        '\t/* ColorOS x86: the firmware often leaves 1024x768, nothing (no VMware Tools) asks for a\n'
        '\t * better size later, and Android keeps its first mode: start at 1920x1080 at least */\n'
        '\tif (stdu->base.pref_width * stdu->base.pref_height < 1920 * 1080 &&\n'
        '\t    dev_priv->stdu_max_width >= 1920 && dev_priv->stdu_max_height >= 1080) {\n'
        '\t\tstdu->base.pref_width = 1920;\n'
        '\t\tstdu->base.pref_height = 1080;\n'
        '\t}\n',
    ),
])
# 6. 描画の完了の印 (fence) を fd で渡すとき (Android は毎フレーム使う。EGL_ANDROID_native_fence_sync)、6.12 の vmwgfx は
#    参照を持たずに fence にコールバックを付ける。受け取った側が先に fd を閉じると、印が立つ前に fence が消えて
#    "Fence ... released with pending signals!" の警告 (スタックの表示つき) が 2 秒に 1 回ほど出る。
#    コールバックの間は参照を 1 つ持ち、コールバックで離す (印が立ってから。fence はもう一覧から外れているので、
#    解放の処理が一覧の鍵を取ろうとして止まることはない)
edit(VMW / "vmwgfx_execbuf.c", [
    (
        '\tvmw_seqno_waiter_remove(ctx->dev_priv);\n'
        '\tkfree(ctx);\n'
        '}\n',
        '\tvmw_seqno_waiter_remove(ctx->dev_priv);\n'
        '\tkfree(ctx);\n'
        '\t/* ColorOS x86: the reference taken when the callback was added. The fence is signaled\n'
        '\t * and off the fence list, so releasing it here does not take the fence manager lock */\n'
        '\tdma_fence_put(f);\n'
        '}\n',
    ),
    (
        '\t\t\tctx->dev_priv = dev_priv;\n'
        '\t\t\tvmw_seqno_waiter_add(dev_priv);\n'
        '\t\t\tif (dma_fence_add_callback(&fence->base, &ctx->base,\n'
        '\t\t\t\t\t\t   seqno_waiter_rm_cb) < 0) {\n'
        '\t\t\t\tvmw_seqno_waiter_remove(dev_priv);\n'
        '\t\t\t\tkfree(ctx);\n'
        '\t\t\t}\n',
        '\t\t\tctx->dev_priv = dev_priv;\n'
        '\t\t\tvmw_seqno_waiter_add(dev_priv);\n'
        '\t\t\t/* ColorOS x86: keep the fence alive until the callback has run */\n'
        '\t\t\tdma_fence_get(&fence->base);\n'
        '\t\t\tif (dma_fence_add_callback(&fence->base, &ctx->base,\n'
        '\t\t\t\t\t\t   seqno_waiter_rm_cb) < 0) {\n'
        '\t\t\t\tvmw_seqno_waiter_remove(dev_priv);\n'
        '\t\t\t\tkfree(ctx);\n'
        '\t\t\t\tdma_fence_put(&fence->base);\n'
        '\t\t\t}\n',
    ),
])
edit(VMW / "vmwgfx_bo.c", [
    (
        '\t\tvmw_surface_unreference(&vbo->dumb_surface);\n',
        '\t\tvmw_cx_dumb_surface_put(&vbo->dumb_surface);	/* ColorOS x86 */\n',
    ),
])
edit(VMW / "vmwgfx_drv.h", [
    (
        'int vmw_dumb_create(struct drm_file *file_priv,\n'
        '\t\t    struct drm_device *dev,\n'
        '\t\t    struct drm_mode_create_dumb *args);\n',
        'int vmw_dumb_create(struct drm_file *file_priv,\n'
        '\t\t    struct drm_device *dev,\n'
        '\t\t    struct drm_mode_create_dumb *args);\n'
        'void vmw_cx_dumb_surface_put(struct vmw_surface **psrf); /* ColorOS x86 */\n',
    ),
])
edit(VMW / "vmwgfx_kms.c", [
    (
        '/**\n'
        ' * vmw_connector_get_modes - implements drm_connector_helper_funcs.get_modes callback\n',
        VMW_EDID_FUNC,
    ),
    (
        '\tvmw_guess_mode_timing(mode);\n'
        '\tdrm_mode_set_name(mode);\n'
        '\n'
        '\tdrm_mode_probed_add(connector, mode);\n',
        '\tvmw_guess_mode_timing(mode);\n'
        '\tdrm_mode_set_name(mode);\n'
        '\tvmw_cx_update_edid(connector, mode);	/* ColorOS x86 */\n'
        '\n'
        '\tdrm_mode_probed_add(connector, mode);\n',
    ),
    (
        # 選べる解像度は推奨の 1 つだけにする (simpledrm と同じ)。一覧 (34 種類) があると、Android (ColorOS) が
        # いちばん大きい 4096x2160 を選んでしまう。解像度は起動時の画面 (GRUB の「Screen resolution」) で決まる
        '\tnum_modes = 1 + drm_add_modes_noedid(connector, max_width, max_height);\n',
        '\t/* ColorOS x86: offer only the preferred mode (the boot resolution). With the full list\n'
        '\t * Android switches to the largest mode (4096x2160). */\n'
        '\t(void)max_width;\n'
        '\t(void)max_height;\n'
        '\tnum_modes = 1;\n',
    ),
])

# ---------------------------------------------------------------- VMware のハイパーコール (2026-11-29 夜)
# QEMU の仮想 PC で Android の電源を切ると、電源が切れずに再起動していた。電源を切る直前のカーネルの後片付け
# (device_shutdown) で、PS/2 マウスの VMware の拡張 (vmmouse。QEMU も vmport で真似ている) を元に戻すところが落ち
# (Oops → panic)、panic の再起動になっていた。
# 6.12 の asm/vmware.h のハイパーコールは、結果を受け取るレジスタ以外 (%rbx・%rcx・%rdx・%rsi・%rdi の一部) は変わらない
# ものとしてコンパイルされる。QEMU の vmmouse は 6 つのレジスタをすべて 32 ビットの値で書き戻すので上位 32 ビットが 0 に
# なり、そこに置かれていたポインターが壊れていた (Oops の RDI = 0x0715c810 = カーネルのアドレスの下位 32 ビット)。
# vmware.h の先頭の説明 (規約) でも 6 つとも出力になりうるので、どのレジスタも変わりうるものとして書く
# (I/O ポートの命令も %dx に書く)。高帯域 (hb) の呼び出しは QEMU に無いので触らない
VMW_HC = [
    (  # vmware_hypercall1: %ebx・%ecx・%edx・%esi・%edi
        '\tasm_inline volatile (VMWARE_HYPERCALL\n'
        '\t\t: "=a" (out0)\n'
        '\t\t: [port] "i" (VMWARE_HYPERVISOR_PORT),\n'
        '\t\t  "a" (VMWARE_HYPERVISOR_MAGIC),\n'
        '\t\t  "b" (in1),\n'
        '\t\t  "c" (cmd),\n'
        '\t\t  "d" (0)\n'
        '\t\t: "cc", "memory");\n',
        '\t/* ColorOS x86: the hypervisor may change any argument register (QEMU\'s vmmouse writes all\n'
        '\t * six back as 32-bit values, clearing the upper halves) */\n'
        '\t{\n'
        '\t\tunsigned long b = in1, c = cmd, d = 0;\n'
        '\n'
        '\t\tasm_inline volatile (VMWARE_HYPERCALL\n'
        '\t\t\t: "=a" (out0), "+b" (b), "+c" (c), "+d" (d)\n'
        '\t\t\t: [port] "i" (VMWARE_HYPERVISOR_PORT),\n'
        '\t\t\t  "a" (VMWARE_HYPERVISOR_MAGIC)\n'
        '\t\t\t: "di", "si", "cc", "memory");\n'
        '\t}\n',
    ),
    (  # vmware_hypercall3: %edx
        '\tasm_inline volatile (VMWARE_HYPERCALL\n'
        '\t\t: "=a" (out0), "=b" (*out1), "=c" (*out2)\n'
        '\t\t: [port] "i" (VMWARE_HYPERVISOR_PORT),\n'
        '\t\t  "a" (VMWARE_HYPERVISOR_MAGIC),\n'
        '\t\t  "b" (in1),\n'
        '\t\t  "c" (cmd),\n'
        '\t\t  "d" (0)\n'
        '\t\t: "di", "si", "cc", "memory");\n',
        '\t{\n'
        '\t\tunsigned long d = 0;\t/* ColorOS x86: %edx may change too */\n'
        '\n'
        '\t\tasm_inline volatile (VMWARE_HYPERCALL\n'
        '\t\t\t: "=a" (out0), "=b" (*out1), "=c" (*out2), "+d" (d)\n'
        '\t\t\t: [port] "i" (VMWARE_HYPERVISOR_PORT),\n'
        '\t\t\t  "a" (VMWARE_HYPERVISOR_MAGIC),\n'
        '\t\t\t  "b" (in1),\n'
        '\t\t\t  "c" (cmd)\n'
        '\t\t\t: "di", "si", "cc", "memory");\n'
        '\t}\n',
    ),
    (  # vmware_hypercall5: %ebx・%edx・%esi・%edi
        '\tasm_inline volatile (VMWARE_HYPERCALL\n'
        '\t\t: "=a" (out0), "=c" (*out2)\n'
        '\t\t: [port] "i" (VMWARE_HYPERVISOR_PORT),\n'
        '\t\t  "a" (VMWARE_HYPERVISOR_MAGIC),\n'
        '\t\t  "b" (in1),\n'
        '\t\t  "c" (cmd),\n'
        '\t\t  "d" (in3),\n'
        '\t\t  "S" (in4),\n'
        '\t\t  "D" (in5)\n'
        '\t\t: "cc", "memory");\n',
        '\t{\n'
        '\t\tunsigned long b = in1, d = in3, si = in4, di = in5;\t/* ColorOS x86 */\n'
        '\n'
        '\t\tasm_inline volatile (VMWARE_HYPERCALL\n'
        '\t\t\t: "=a" (out0), "=c" (*out2), "+b" (b), "+d" (d), "+S" (si), "+D" (di)\n'
        '\t\t\t: [port] "i" (VMWARE_HYPERVISOR_PORT),\n'
        '\t\t\t  "a" (VMWARE_HYPERVISOR_MAGIC),\n'
        '\t\t\t  "c" (cmd)\n'
        '\t\t\t: "cc", "memory");\n'
        '\t}\n',
    ),
    (  # vmware_hypercall6: %ebx
        '\tasm_inline volatile (VMWARE_HYPERCALL\n'
        '\t\t: "=a" (out0), "=c" (*out2), "=d" (*out3), "=S" (*out4),\n'
        '\t\t  "=D" (*out5)\n'
        '\t\t: [port] "i" (VMWARE_HYPERVISOR_PORT),\n'
        '\t\t  "a" (VMWARE_HYPERVISOR_MAGIC),\n'
        '\t\t  "b" (in1),\n'
        '\t\t  "c" (cmd),\n'
        '\t\t  "d" (in3)\n'
        '\t\t: "cc", "memory");\n',
        '\t{\n'
        '\t\tunsigned long b = in1;\t/* ColorOS x86: %ebx may change too */\n'
        '\n'
        '\t\tasm_inline volatile (VMWARE_HYPERCALL\n'
        '\t\t\t: "=a" (out0), "=c" (*out2), "=d" (*out3), "=S" (*out4),\n'
        '\t\t\t  "=D" (*out5), "+b" (b)\n'
        '\t\t\t: [port] "i" (VMWARE_HYPERVISOR_PORT),\n'
        '\t\t\t  "a" (VMWARE_HYPERVISOR_MAGIC),\n'
        '\t\t\t  "c" (cmd),\n'
        '\t\t\t  "d" (in3)\n'
        '\t\t\t: "cc", "memory");\n'
        '\t}\n',
    ),
    (  # vmware_hypercall7: %esi・%edi
        '\tasm_inline volatile (VMWARE_HYPERCALL\n'
        '\t\t: "=a" (out0), "=b" (*out1), "=c" (*out2), "=d" (*out3)\n'
        '\t\t: [port] "i" (VMWARE_HYPERVISOR_PORT),\n'
        '\t\t  "a" (VMWARE_HYPERVISOR_MAGIC),\n'
        '\t\t  "b" (in1),\n'
        '\t\t  "c" (cmd),\n'
        '\t\t  "d" (in3),\n'
        '\t\t  "S" (in4),\n'
        '\t\t  "D" (in5)\n'
        '\t\t: "cc", "memory");\n',
        '\t{\n'
        '\t\tunsigned long si = in4, di = in5;\t/* ColorOS x86: %esi and %edi may change too */\n'
        '\n'
        '\t\tasm_inline volatile (VMWARE_HYPERCALL\n'
        '\t\t\t: "=a" (out0), "=b" (*out1), "=c" (*out2), "=d" (*out3),\n'
        '\t\t\t  "+S" (si), "+D" (di)\n'
        '\t\t\t: [port] "i" (VMWARE_HYPERVISOR_PORT),\n'
        '\t\t\t  "a" (VMWARE_HYPERVISOR_MAGIC),\n'
        '\t\t\t  "b" (in1),\n'
        '\t\t\t  "c" (cmd),\n'
        '\t\t\t  "d" (in3)\n'
        '\t\t\t: "cc", "memory");\n'
        '\t}\n',
    ),
]
edit(k / "arch/x86/include/asm/vmware.h", VMW_HC)
