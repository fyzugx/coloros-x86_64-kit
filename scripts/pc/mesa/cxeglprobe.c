/*
 * ColorOS x86 (PC): cxeglprobe checks, before Android is told to use it, that Mesa's OpenGL ES
 * (/vendor/lib64/egl/libEGL_mesa.so with the svga driver) works on a VMware / VirtualBox virtual
 * GPU (the vmwgfx kernel driver). SurfaceFlinger and the apps then draw with OpenGL ES on the
 * host's GPU instead of ANGLE + SwiftShader on the CPU.
 *
 *   cxeglprobe <libEGL_mesa.so> <render node, e.g. /dev/dri/renderD128>
 *
 * 1. Asks vmwgfx whether the virtual GPU has 3D and DirectX 10 contexts (DRM_VMW_GET_PARAM).
 *    Without DX the screen cannot show Android's RGBA buffers in the right colors (the kernel
 *    makes RGBA dumb buffers only with DX), so the caller must not use vmwgfx at all.
 * 2. Opens Mesa's EGL, makes an OpenGL ES 3 context current without a surface (EGL_KHR_surfaceless_context;
 *    Android draws to window surfaces, which need a window), clears a small framebuffer object to a known
 *    colour and reads it back (the whole path through the svga driver and the host).
 *
 * Prints one line:
 *   "ok <GL_RENDERER> (<GL_VERSION>)"   exit 0  OpenGL ES works
 *   "kms <reason>"                      exit 1  DX is there but Mesa's GL does not work (the screen
 *                                               can still be shown, with CPU rendering)
 *   "no3d <reason>"                     exit 2  no 3D/DX: do not use vmwgfx
 * Built with the NDK by 85_build_pc_mesa.sh, run at boot by /odm/bin/coloros_x86_gpu.sh.
 *
 * SPDX-License-Identifier: MIT
 */
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>

/* from vmwgfx_drm.h (DRM_COMMAND_BASE is 0x40) */
struct cx_vmw_getparam_arg {
   uint64_t value;
   uint32_t param;
   uint32_t pad64;
};
#define CX_DRM_IOCTL_VMW_GET_PARAM _IOWR('d', 0x40 + 0, struct cx_vmw_getparam_arg)
#define CX_VMW_PARAM_3D 2
#define CX_VMW_PARAM_DX 12
#define CX_VMW_PARAM_SM4_1 14
#define CX_VMW_PARAM_SM5 15
#define CX_VMW_PARAM_GL43 16

static int
vmw_param(int fd, uint32_t param, uint64_t *value)
{
   struct cx_vmw_getparam_arg arg = { .param = param };
   if (ioctl(fd, CX_DRM_IOCTL_VMW_GET_PARAM, &arg) != 0)
      return -errno;
   *value = arg.value;
   return 0;
}

#define LOAD(type, name)                                                        \
   type name = (type)dlsym(egl, #name);                                         \
   if (!name) name = (type)(get_proc ? get_proc(#name) : NULL);                 \
   if (!name) { printf("kms Mesa's EGL has no %s\n", #name); return 1; }

int
main(int argc, char **argv)
{
   if (argc < 3) {
      fprintf(stderr, "usage: %s <libEGL_mesa.so> <render node>\n", argv[0]);
      return 3;
   }
   int fd = open(argv[2], O_RDWR | O_CLOEXEC);
   if (fd < 0) {
      printf("no3d cannot open %s: %s\n", argv[2], strerror(errno));
      return 2;
   }
   uint64_t has3d = 0, dx = 0, sm41 = 0, sm5 = 0, gl43 = 0;
   int r = vmw_param(fd, CX_VMW_PARAM_3D, &has3d);
   if (r) {
      printf("no3d %s is not vmwgfx (%s)\n", argv[2], strerror(-r));
      return 2;
   }
   vmw_param(fd, CX_VMW_PARAM_DX, &dx);
   vmw_param(fd, CX_VMW_PARAM_SM4_1, &sm41);
   vmw_param(fd, CX_VMW_PARAM_SM5, &sm5);
   vmw_param(fd, CX_VMW_PARAM_GL43, &gl43);
   close(fd);
   if (!has3d || !dx) {
      printf("no3d the virtual GPU has no %s (turn on 3D acceleration in the VM's display settings)\n",
             has3d ? "DirectX 10 contexts" : "3D");
      return 2;
   }
   char caps[64];
   snprintf(caps, sizeof(caps), "DX%s%s%s", sm41 ? " SM4.1" : "", sm5 ? " SM5" : "", gl43 ? " GL4.3" : "");

   void *egl = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
   if (!egl) {
      printf("kms cannot load Mesa's EGL (%s): %s\n", caps, dlerror());
      return 1;
   }
   PFNEGLGETPROCADDRESSPROC get_proc = (PFNEGLGETPROCADDRESSPROC)dlsym(egl, "eglGetProcAddress");
   LOAD(PFNEGLGETDISPLAYPROC, eglGetDisplay);
   LOAD(PFNEGLINITIALIZEPROC, eglInitialize);
   LOAD(PFNEGLBINDAPIPROC, eglBindAPI);
   LOAD(PFNEGLCHOOSECONFIGPROC, eglChooseConfig);
   LOAD(PFNEGLCREATECONTEXTPROC, eglCreateContext);
   LOAD(PFNEGLMAKECURRENTPROC, eglMakeCurrent);
   LOAD(PFNEGLGETERRORPROC, eglGetError);
   LOAD(PFNEGLTERMINATEPROC, eglTerminate);
   LOAD(PFNEGLQUERYSTRINGPROC, eglQueryString);

   EGLDisplay dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
   EGLint major = 0, minor = 0;
   if (dpy == EGL_NO_DISPLAY || !eglInitialize(dpy, &major, &minor)) {
      printf("kms eglInitialize failed (0x%x, %s)\n", eglGetError(), caps);
      return 1;
   }
   const char *exts = eglQueryString(dpy, EGL_EXTENSIONS);
   if (!exts || !strstr(exts, "EGL_ANDROID_image_native_buffer") || !strstr(exts, "EGL_ANDROID_native_fence_sync") ||
       !strstr(exts, "EGL_KHR_surfaceless_context")) {
      printf("kms EGL lacks Android extensions (%s)\n", caps);
      return 1;
   }
   static const EGLint cfg_attr[] = {
      EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
      EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE,
   };
   EGLConfig cfg;
   EGLint n = 0;
   if (!eglBindAPI(EGL_OPENGL_ES_API) || !eglChooseConfig(dpy, cfg_attr, &cfg, 1, &n) || n < 1) {
      printf("kms no RGBA8888 OpenGL ES 3 window config (0x%x, %s)\n", eglGetError(), caps);
      return 1;
   }
   static const EGLint ctx_attr[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
   EGLContext ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ctx_attr);
   if (!ctx) {
      printf("kms cannot create an OpenGL ES 3 context (0x%x, %s)\n", eglGetError(), caps);
      return 1;
   }
   if (!eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, ctx)) {
      printf("kms cannot make the OpenGL ES 3 context current (0x%x, %s)\n", eglGetError(), caps);
      return 1;
   }
   PFNGLGETSTRINGPROC glGetString_ = (PFNGLGETSTRINGPROC)get_proc("glGetString");
   PFNGLCLEARCOLORPROC glClearColor_ = (PFNGLCLEARCOLORPROC)get_proc("glClearColor");
   PFNGLCLEARPROC glClear_ = (PFNGLCLEARPROC)get_proc("glClear");
   PFNGLREADPIXELSPROC glReadPixels_ = (PFNGLREADPIXELSPROC)get_proc("glReadPixels");
   PFNGLGETERRORPROC glGetError_ = (PFNGLGETERRORPROC)get_proc("glGetError");
   PFNGLGENFRAMEBUFFERSPROC glGenFramebuffers_ = (PFNGLGENFRAMEBUFFERSPROC)get_proc("glGenFramebuffers");
   PFNGLBINDFRAMEBUFFERPROC glBindFramebuffer_ = (PFNGLBINDFRAMEBUFFERPROC)get_proc("glBindFramebuffer");
   PFNGLGENRENDERBUFFERSPROC glGenRenderbuffers_ = (PFNGLGENRENDERBUFFERSPROC)get_proc("glGenRenderbuffers");
   PFNGLBINDRENDERBUFFERPROC glBindRenderbuffer_ = (PFNGLBINDRENDERBUFFERPROC)get_proc("glBindRenderbuffer");
   PFNGLRENDERBUFFERSTORAGEPROC glRenderbufferStorage_ = (PFNGLRENDERBUFFERSTORAGEPROC)get_proc("glRenderbufferStorage");
   PFNGLFRAMEBUFFERRENDERBUFFERPROC glFramebufferRenderbuffer_ =
      (PFNGLFRAMEBUFFERRENDERBUFFERPROC)get_proc("glFramebufferRenderbuffer");
   PFNGLCHECKFRAMEBUFFERSTATUSPROC glCheckFramebufferStatus_ =
      (PFNGLCHECKFRAMEBUFFERSTATUSPROC)get_proc("glCheckFramebufferStatus");
   if (!glGetString_ || !glClearColor_ || !glClear_ || !glReadPixels_ || !glGetError_ || !glGenFramebuffers_ ||
       !glBindFramebuffer_ || !glGenRenderbuffers_ || !glBindRenderbuffer_ || !glRenderbufferStorage_ ||
       !glFramebufferRenderbuffer_ || !glCheckFramebufferStatus_) {
      printf("kms OpenGL ES functions are missing (%s)\n", caps);
      return 1;
   }
   const char *renderer = (const char *)glGetString_(GL_RENDERER);
   const char *version = (const char *)glGetString_(GL_VERSION);
   GLuint fbo = 0, rb = 0;
   glGenFramebuffers_(1, &fbo);
   glBindFramebuffer_(GL_FRAMEBUFFER, fbo);
   glGenRenderbuffers_(1, &rb);
   glBindRenderbuffer_(GL_RENDERBUFFER, rb);
   glRenderbufferStorage_(GL_RENDERBUFFER, GL_RGBA8, 64, 64);
   glFramebufferRenderbuffer_(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, rb);
   if (glCheckFramebufferStatus_(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
      printf("kms an RGBA8 framebuffer is not complete (%s)\n", renderer ? renderer : "?");
      return 1;
   }
   uint8_t px[4] = { 0 };
   glClearColor_(1.0f, 0.5f, 0.0f, 1.0f);
   glClear_(GL_COLOR_BUFFER_BIT);
   glReadPixels_(10, 10, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
   GLenum err = glGetError_();
   if (err != GL_NO_ERROR || px[0] < 250 || px[1] < 120 || px[1] > 135 || px[2] > 5) {
      printf("kms drawing did not work (GL error 0x%x, pixel %u,%u,%u,%u, %s)\n", err, px[0], px[1], px[2],
             px[3], renderer ? renderer : "?");
      return 1;
   }
   if (!renderer || strstr(renderer, "llvmpipe") || strstr(renderer, "softpipe")) {
      printf("kms Mesa fell back to software (%s)\n", renderer ? renderer : "?");
      return 1;
   }
   printf("ok %s (%s; EGL %d.%d; %s)\n", renderer, version ? version : "?", major, minor, caps);
   eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
   eglTerminate(dpy);
   return 0;
}
