/*
 * cxgltest: VMware の GPU (Mesa の svga) で、テクスチャの形式ごとに「書いた画素がそのまま読めるか」を確かめる試験
 * (ColorOS x86 PC。2026-11-28。アイコンの崩れの調査用。ISO には入れない)。
 *
 *   各試験は、模様 (x と y から決まる値) をテクスチャに書き、同じ大きさの RGBA の描画面に 1 対 1 で描いてから
 *   読み戻して比べる。違った画素の数と、最初に違った場所を出す。
 *     gl-r8 / gl-alpha8 / gl-lum8 / gl-rgba8  : ふつうの GL のテクスチャ (glTexImage2D)
 *     ahb-r8 / ahb-rgba8                      : AHardwareBuffer (Android の画面のメモリ。minigbm の dumb buffer) を
 *                                               EGLImage にしたテクスチャ (HWUI の「ハードウェアのビットマップ」と同じ道)
 *
 * ビルド: x86_64-linux-android35-clang -O2 -o cxgltest cxgltest.c -lEGL -lGLESv3 -lnativewindow
 */
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <android/hardware_buffer.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static PFNEGLGETNATIVECLIENTBUFFERANDROIDPROC p_getNativeClientBuffer;
static PFNEGLCREATEIMAGEKHRPROC p_createImage;
static PFNEGLDESTROYIMAGEKHRPROC p_destroyImage;
static PFNGLEGLIMAGETARGETTEXTURE2DOESPROC p_imageTargetTexture;
static EGLDisplay g_dpy;
static GLuint g_prog, g_prog_a;

static GLuint compile(GLenum type, const char *src)
{
	GLuint s = glCreateShader(type);
	glShaderSource(s, 1, &src, NULL);
	glCompileShader(s);
	GLint ok = 0;
	glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
	if (!ok) {
		char log[512];
		glGetShaderInfoLog(s, sizeof log, NULL, log);
		fprintf(stderr, "shader: %s\n", log);
		exit(1);
	}
	return s;
}

static GLuint program(const char *fs)
{
	static const char *vs = "#version 300 es\n"
				"in vec2 p; out vec2 uv;\n"
				"void main() { uv = p * 0.5 + 0.5; gl_Position = vec4(p, 0.0, 1.0); }\n";
	GLuint pr = glCreateProgram();
	glAttachShader(pr, compile(GL_VERTEX_SHADER, vs));
	glAttachShader(pr, compile(GL_FRAGMENT_SHADER, fs));
	glBindAttribLocation(pr, 0, "p");
	glLinkProgram(pr);
	return pr;
}

static unsigned char pattern(int x, int y)
{
	return (unsigned char)((x * 7 + y * 13 + (x * y) % 5) & 0xff);
}

/* tex を w x h の RGBA の描画面に描いて読み戻し、chan (0=R, 3=A) を模様と比べる。違った画素の数を返す */
static int draw_and_compare(GLuint tex, GLenum target, int w, int h, int chan, int use_alpha_prog, const char *name)
{
	GLuint fbo, rb;
	glGenRenderbuffers(1, &rb);
	glBindRenderbuffer(GL_RENDERBUFFER, rb);
	glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, w, h);
	glGenFramebuffers(1, &fbo);
	glBindFramebuffer(GL_FRAMEBUFFER, fbo);
	glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, rb);
	if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
		printf("%-10s %3dx%-3d framebuffer incomplete\n", name, w, h);
		return -1;
	}
	glViewport(0, 0, w, h);
	glClearColor(0, 0, 0, 0);
	glClear(GL_COLOR_BUFFER_BIT);
	glUseProgram(use_alpha_prog ? g_prog_a : g_prog);
	glActiveTexture(GL_TEXTURE0);
	glBindTexture(target, tex);
	glTexParameteri(target, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
	glTexParameteri(target, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
	glTexParameteri(target, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
	glTexParameteri(target, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
	static const float quad[] = { -1, -1, 1, -1, -1, 1, 1, 1 };
	glBindBuffer(GL_ARRAY_BUFFER, 0);
	glEnableVertexAttribArray(0);
	glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, quad);
	glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
	unsigned char *out = malloc((size_t)w * h * 4);
	glPixelStorei(GL_PACK_ALIGNMENT, 1);
	glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, out);
	int bad = 0, fx = -1, fy = -1, got = 0, want = 0;
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++) {
			unsigned char v = out[((size_t)y * w + x) * 4 + chan], e = pattern(x, y);
			if (abs((int)v - (int)e) > 1) {
				if (!bad) {
					fx = x;
					fy = y;
					got = v;
					want = e;
				}
				bad++;
			}
		}
	if (bad)
		printf("%-10s %3dx%-3d BAD %d/%d pixels (first at %d,%d: got %d, want %d)\n", name, w, h, bad, w * h, fx, fy,
		       got, want);
	else
		printf("%-10s %3dx%-3d ok\n", name, w, h);
	free(out);
	glDeleteFramebuffers(1, &fbo);
	glDeleteRenderbuffers(1, &rb);
	return bad;
}

static void test_gl(GLenum ifmt, GLenum fmt, int bpp, int chan, int alpha_prog, int w, int h, const char *name)
{
	unsigned char *px = malloc((size_t)w * h * bpp);
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++)
			for (int c = 0; c < bpp; c++)
				px[((size_t)y * w + x) * bpp + c] = pattern(x, y);
	GLuint tex;
	glGenTextures(1, &tex);
	glBindTexture(GL_TEXTURE_2D, tex);
	glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
	glTexImage2D(GL_TEXTURE_2D, 0, (GLint)ifmt, w, h, 0, fmt, GL_UNSIGNED_BYTE, px);
	GLenum err = glGetError();
	if (err)
		printf("%-10s %3dx%-3d glTexImage2D error 0x%x\n", name, w, h, err);
	else
		draw_and_compare(tex, GL_TEXTURE_2D, w, h, chan, alpha_prog, name);
	glDeleteTextures(1, &tex);
	free(px);
}

static void test_ahb(uint32_t ahb_fmt, GLenum fmt, int bpp, int chan, int w, int h, const char *name)
{
	AHardwareBuffer_Desc d = { 0 };
	d.width = (uint32_t)w;
	d.height = (uint32_t)h;
	d.layers = 1;
	d.format = ahb_fmt;
	d.usage = AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE | AHARDWAREBUFFER_USAGE_CPU_READ_NEVER |
		  AHARDWAREBUFFER_USAGE_CPU_WRITE_NEVER;
	AHardwareBuffer *buf = NULL;
	if (!AHardwareBuffer_isSupported(&d)) {
		printf("%-10s %3dx%-3d not supported by the allocator\n", name, w, h);
		return;
	}
	if (AHardwareBuffer_allocate(&d, &buf) != 0) {
		printf("%-10s %3dx%-3d allocation failed\n", name, w, h);
		return;
	}
	AHardwareBuffer_Desc real;
	AHardwareBuffer_describe(buf, &real);
	EGLClientBuffer cb = p_getNativeClientBuffer(buf);
	EGLint attrs[] = { EGL_IMAGE_PRESERVED_KHR, EGL_TRUE, EGL_NONE };
	EGLImageKHR img = p_createImage(g_dpy, EGL_NO_CONTEXT, EGL_NATIVE_BUFFER_ANDROID, cb, attrs);
	if (img == EGL_NO_IMAGE_KHR) {
		printf("%-10s %3dx%-3d eglCreateImageKHR failed 0x%x (stride %u)\n", name, w, h, eglGetError(), real.stride);
		AHardwareBuffer_release(buf);
		return;
	}
	GLuint tex;
	glGenTextures(1, &tex);
	glBindTexture(GL_TEXTURE_2D, tex);
	p_imageTargetTexture(GL_TEXTURE_2D, img);
	unsigned char *px = malloc((size_t)w * h * bpp);
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++)
			for (int c = 0; c < bpp; c++)
				px[((size_t)y * w + x) * bpp + c] = pattern(x, y);
	glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
	glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, w, h, fmt, GL_UNSIGNED_BYTE, px);
	GLenum err = glGetError();
	printf("%-10s %3dx%-3d (stride %u px)%s ", name, w, h, real.stride, err ? " upload error" : "");
	glFinish();
	draw_and_compare(tex, GL_TEXTURE_2D, w, h, chan, 0, "");
	glDeleteTextures(1, &tex);
	p_destroyImage(g_dpy, img);
	AHardwareBuffer_release(buf);
	free(px);
}

/* ミップマップ: w x h の 4 色 (左上 赤・右上 緑・左下 青・右下 白) のテクスチャを作り、glGenerateMipmap してから
 * dw x dw に縮めて描く。4 つの角の近くの色と、縮みの具合 (赤の範囲の右端) を出す */
static void test_mip(int w, int h, int dw, int gen_after_upload, const char *name)
{
	unsigned char *px = malloc((size_t)w * h * 4);
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++) {
			unsigned char *p = px + ((size_t)y * w + x) * 4;
			int r = y >= h / 2, c = x >= w / 2;   /* GL の行 0 は下。r=1 が上半分 */
			p[0] = (r && !c) || (!r && c) ? 255 : 0;
			p[1] = (r && c) || (!r && c) ? 255 : 0;
			p[2] = (!r) ? 255 : 0;
			p[3] = 255;
			if (r && !c) { p[0] = 255; p[1] = 0; p[2] = 0; }      /* 左上 赤 */
			if (r && c) { p[0] = 0; p[1] = 255; p[2] = 0; }       /* 右上 緑 */
			if (!r && !c) { p[0] = 0; p[1] = 0; p[2] = 255; }     /* 左下 青 */
			if (!r && c) { p[0] = 255; p[1] = 255; p[2] = 255; }  /* 右下 白 */
		}
	GLuint tex;
	glGenTextures(1, &tex);
	glBindTexture(GL_TEXTURE_2D, tex);
	glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
	if (gen_after_upload) {
		glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, px);
	} else {
		int levels = 1;
		for (int s = w > h ? w : h; s > 1; s >>= 1)
			levels++;
		glTexStorage2D(GL_TEXTURE_2D, levels, GL_RGBA8, w, h);
		glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, px);
	}
	glGenerateMipmap(GL_TEXTURE_2D);
	GLuint fbo, rb;
	glGenRenderbuffers(1, &rb);
	glBindRenderbuffer(GL_RENDERBUFFER, rb);
	glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, dw, dw);
	glGenFramebuffers(1, &fbo);
	glBindFramebuffer(GL_FRAMEBUFFER, fbo);
	glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, rb);
	glViewport(0, 0, dw, dw);
	glClearColor(0, 0, 0, 0);
	glClear(GL_COLOR_BUFFER_BIT);
	glUseProgram(g_prog);
	glBindTexture(GL_TEXTURE_2D, tex);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
	static const float quad[] = { -1, -1, 1, -1, -1, 1, 1, 1 };
	glBindBuffer(GL_ARRAY_BUFFER, 0);
	glEnableVertexAttribArray(0);
	glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, quad);
	glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
	unsigned char *out = malloc((size_t)dw * dw * 4);
	glPixelStorei(GL_PACK_ALIGNMENT, 1);
	glReadPixels(0, 0, dw, dw, GL_RGBA, GL_UNSIGNED_BYTE, out);
	/* 上の行 (y = dw - 2) で、赤が続く右端 */
	int yrow = dw - 2, red_end = -1;
	for (int x = 0; x < dw; x++) {
		unsigned char *p = out + ((size_t)yrow * dw + x) * 4;
		if (p[0] > 200 && p[1] < 60 && p[2] < 60)
			red_end = x;
	}
	unsigned char *tl = out + ((size_t)(dw - 3) * dw + 2) * 4, *br = out + ((size_t)2 * dw + dw - 3) * 4,
		      *mid = out + ((size_t)(dw / 2) * dw + dw / 2) * 4;
	printf("%-10s %3dx%-3d -> %2d: %s red until x=%d (want ~%d); top-left %d,%d,%d  bottom-right %d,%d,%d,a%d  centre %d,%d,%d,a%d\n",
	       name, w, h, dw, gen_after_upload ? "teximage" : "storage ", red_end, dw / 2 - 1, tl[0], tl[1], tl[2], br[0],
	       br[1], br[2], br[3], mid[0], mid[1], mid[2], mid[3]);
	free(out);
	free(px);
	glDeleteFramebuffers(1, &fbo);
	glDeleteRenderbuffers(1, &rb);
	glDeleteTextures(1, &tex);
}

/* 4 色の模様 (左上 赤・右上 緑・左下 青・右下 白。GL の行 0 は下) */
static void quad_pattern(unsigned char *px, int w, int h)
{
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++) {
			unsigned char *p = px + ((size_t)y * w + x) * 4;
			int top = y >= h / 2, right = x >= w / 2;
			p[0] = (top && !right) || (!top && right) ? 255 : 0;
			p[1] = right ? 255 : 0;
			p[2] = !top ? 255 : 0;
			p[3] = 255;
		}
}

/* fbo (dw x dw) の上の行で、赤が続く右端と、右下の色 */
static void report_quads(const char *name, int dw)
{
	unsigned char *out = malloc((size_t)dw * dw * 4);
	glPixelStorei(GL_PACK_ALIGNMENT, 1);
	glReadPixels(0, 0, dw, dw, GL_RGBA, GL_UNSIGNED_BYTE, out);
	int yrow = dw - 2, red_end = -1;
	for (int x = 0; x < dw; x++) {
		unsigned char *p = out + ((size_t)yrow * dw + x) * 4;
		if (p[0] > 200 && p[1] < 60 && p[2] < 60)
			red_end = x;
	}
	unsigned char *br = out + ((size_t)2 * dw + dw - 3) * 4;
	printf("%-28s -> %2d: red until x=%d (want ~%d), bottom-right %d,%d,%d,a%d\n", name, dw, red_end, dw / 2 - 1,
	       br[0], br[1], br[2], br[3]);
	free(out);
}

static GLuint make_fbo(int dw, GLuint *rb)
{
	GLuint fbo;
	glGenRenderbuffers(1, rb);
	glBindRenderbuffer(GL_RENDERBUFFER, *rb);
	glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, dw, dw);
	glGenFramebuffers(1, &fbo);
	glBindFramebuffer(GL_FRAMEBUFFER, fbo);
	glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, *rb);
	glViewport(0, 0, dw, dw);
	glClearColor(0, 0, 0, 0);
	glClear(GL_COLOR_BUFFER_BIT);
	return fbo;
}

static void draw_quad(GLuint prog, GLenum target, GLuint tex, GLenum minf)
{
	glUseProgram(prog);
	glActiveTexture(GL_TEXTURE0);
	glBindTexture(target, tex);
	glTexParameteri(target, GL_TEXTURE_MIN_FILTER, (GLint)minf);
	glTexParameteri(target, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
	glTexParameteri(target, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
	glTexParameteri(target, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
	static const float quad[] = { -1, -1, 1, -1, -1, 1, 1, 1 };
	glBindBuffer(GL_ARRAY_BUFFER, 0);
	glEnableVertexAttribArray(0);
	glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, quad);
	glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
}

/* ハードウェアのビットマップ (AHB) を w x w で作って模様を書き、HWUI/Skia がしそうな描き方で dw に縮めて描く */
static void test_ahb_draw(int w, int dw, GLuint prog_ext)
{
	AHardwareBuffer_Desc d = { 0 };
	d.width = d.height = (uint32_t)w;
	d.layers = 1;
	d.format = AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM;
	d.usage = AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE | AHARDWAREBUFFER_USAGE_CPU_READ_NEVER |
		  AHARDWAREBUFFER_USAGE_CPU_WRITE_NEVER;
	AHardwareBuffer *buf = NULL;
	if (AHardwareBuffer_allocate(&d, &buf) != 0) {
		printf("ahb %d: allocation failed\n", w);
		return;
	}
	AHardwareBuffer_Desc real;
	AHardwareBuffer_describe(buf, &real);
	EGLint attrs[] = { EGL_IMAGE_PRESERVED_KHR, EGL_TRUE, EGL_NONE };
	EGLImageKHR img = p_createImage(g_dpy, EGL_NO_CONTEXT, EGL_NATIVE_BUFFER_ANDROID, p_getNativeClientBuffer(buf), attrs);
	unsigned char *px = malloc((size_t)w * w * 4);
	quad_pattern(px, w, w);
	GLuint t2d;
	glGenTextures(1, &t2d);
	glBindTexture(GL_TEXTURE_2D, t2d);
	p_imageTargetTexture(GL_TEXTURE_2D, img);
	glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
	glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, w, w, GL_RGBA, GL_UNSIGNED_BYTE, px);
	glFinish();
	char name[64];
	GLuint rb, fbo;
	/* 1. GL_TEXTURE_2D のまま縮めて描く (LINEAR) */
	fbo = make_fbo(dw, &rb);
	draw_quad(g_prog, GL_TEXTURE_2D, t2d, GL_LINEAR);
	snprintf(name, sizeof name, "ahb %d (stride %u) 2D", w, real.stride);
	report_quads(name, dw);
	glDeleteFramebuffers(1, &fbo);
	glDeleteRenderbuffers(1, &rb);
	/* 2. GL_TEXTURE_EXTERNAL_OES として縮めて描く */
	GLuint text;
	glGenTextures(1, &text);
	glBindTexture(GL_TEXTURE_EXTERNAL_OES, text);
	p_imageTargetTexture(GL_TEXTURE_EXTERNAL_OES, img);
	fbo = make_fbo(dw, &rb);
	draw_quad(prog_ext, GL_TEXTURE_EXTERNAL_OES, text, GL_LINEAR);
	snprintf(name, sizeof name, "ahb %d external", w);
	report_quads(name, dw);
	glDeleteFramebuffers(1, &fbo);
	glDeleteRenderbuffers(1, &rb);
	/* 3. ミップマップ付きのテクスチャに写して (Skia の「縮めて描くときの写し」)、ミップマップで縮めて描く */
	int levels = 1;
	for (int s = w; s > 1; s >>= 1)
		levels++;
	GLuint tm;
	glGenTextures(1, &tm);
	glBindTexture(GL_TEXTURE_2D, tm);
	glTexStorage2D(GL_TEXTURE_2D, levels, GL_RGBA8, w, w);
	GLuint src_fbo;
	glGenFramebuffers(1, &src_fbo);
	glBindFramebuffer(GL_FRAMEBUFFER, src_fbo);
	glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t2d, 0);
	glBindTexture(GL_TEXTURE_2D, tm);
	glCopyTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, 0, 0, w, w);
	glGenerateMipmap(GL_TEXTURE_2D);
	glDeleteFramebuffers(1, &src_fbo);
	fbo = make_fbo(dw, &rb);
	draw_quad(g_prog, GL_TEXTURE_2D, tm, GL_LINEAR_MIPMAP_LINEAR);
	snprintf(name, sizeof name, "ahb %d copy+mip", w);
	report_quads(name, dw);
	glDeleteFramebuffers(1, &fbo);
	glDeleteRenderbuffers(1, &rb);
	/* 4. 写しを描画で作る (Skia が描いて写すとき) */
	GLuint td;
	glGenTextures(1, &td);
	glBindTexture(GL_TEXTURE_2D, td);
	glTexStorage2D(GL_TEXTURE_2D, levels, GL_RGBA8, w, w);
	GLuint dst_fbo;
	glGenFramebuffers(1, &dst_fbo);
	glBindFramebuffer(GL_FRAMEBUFFER, dst_fbo);
	glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, td, 0);
	glViewport(0, 0, w, w);
	draw_quad(g_prog, GL_TEXTURE_2D, t2d, GL_NEAREST);
	glBindTexture(GL_TEXTURE_2D, td);
	glGenerateMipmap(GL_TEXTURE_2D);
	glDeleteFramebuffers(1, &dst_fbo);
	fbo = make_fbo(dw, &rb);
	draw_quad(g_prog, GL_TEXTURE_2D, td, GL_LINEAR_MIPMAP_LINEAR);
	snprintf(name, sizeof name, "ahb %d draw-copy+mip", w);
	report_quads(name, dw);
	glDeleteFramebuffers(1, &fbo);
	glDeleteRenderbuffers(1, &rb);
	glDeleteTextures(1, &t2d);
	glDeleteTextures(1, &text);
	glDeleteTextures(1, &tm);
	glDeleteTextures(1, &td);
	p_destroyImage(g_dpy, img);
	AHardwareBuffer_release(buf);
	free(px);
}

/* 動画の YUV バッファー (YV12) を CPU で書いて外部テクスチャとして描き、BT.601 (狭い範囲) で変換した明るさと比べる。
 * そのあとバッファーを書き換えて結び付け直し (Skia と同じ)、絵が追いつくかも見る (2026-11-29) */
static int yuv_expect(int y)
{
	int v = (int)((y - 16) * 1.164383f + 0.5f);
	return v < 0 ? 0 : v > 255 ? 255 : v;
}

static void yuv_fill(AHardwareBuffer *buf, int w, int h, int invert)
{
	AHardwareBuffer_Planes pl;
	if (AHardwareBuffer_lockPlanes(buf, AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN, -1, NULL, &pl) != 0) {
		printf("yuv: lockPlanes failed\n");
		return;
	}
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++) {
			int v = 16 + pattern(x, y) * 219 / 255;
			((unsigned char *)pl.planes[0].data)[(size_t)y * pl.planes[0].rowStride + (size_t)x * pl.planes[0].pixelStride] =
				(unsigned char)(invert ? 235 + 16 - v : v);
		}
	for (int p = 1; p < 3 && p < (int)pl.planeCount; p++)
		for (int y = 0; y < (h + 1) / 2; y++)
			for (int x = 0; x < (w + 1) / 2; x++)
				((unsigned char *)pl.planes[p].data)[(size_t)y * pl.planes[p].rowStride + (size_t)x * pl.planes[p].pixelStride] = 128;
	AHardwareBuffer_unlock(buf, NULL);
}

static void test_yuv(int w, int h, GLuint prog_ext)
{
	AHardwareBuffer_Desc d = { 0 };
	d.width = (uint32_t)w;
	d.height = (uint32_t)h;
	d.layers = 1;
	d.format = 0x32315659; /* YV12 (HAL_PIXEL_FORMAT_YV12): what the software video decoders write */
	d.usage = AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE | AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN | AHARDWAREBUFFER_USAGE_CPU_READ_NEVER;
	AHardwareBuffer *buf = NULL;
	if (AHardwareBuffer_allocate(&d, &buf) != 0) {
		printf("yuv %dx%d: allocation failed\n", w, h);
		return;
	}
	for (int round = 0; round < 2; round++) {
		yuv_fill(buf, w, h, round);
		static EGLImageKHR img;
		static GLuint tex;
		if (round == 0) {
			EGLint attrs[] = { EGL_IMAGE_PRESERVED_KHR, EGL_TRUE, EGL_NONE };
			img = p_createImage(g_dpy, EGL_NO_CONTEXT, EGL_NATIVE_BUFFER_ANDROID, p_getNativeClientBuffer(buf), attrs);
			if (img == EGL_NO_IMAGE_KHR) {
				printf("yuv %dx%d: eglCreateImage FAILED (0x%x)\n", w, h, eglGetError());
				AHardwareBuffer_release(buf);
				return;
			}
			glGenTextures(1, &tex);
		}
		glBindTexture(GL_TEXTURE_EXTERNAL_OES, tex);
		p_imageTargetTexture(GL_TEXTURE_EXTERNAL_OES, img); /* Skia: every time before drawing */
		GLuint fbo, rb;
		glGenRenderbuffers(1, &rb);
		glBindRenderbuffer(GL_RENDERBUFFER, rb);
		glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, w, h);
		glGenFramebuffers(1, &fbo);
		glBindFramebuffer(GL_FRAMEBUFFER, fbo);
		glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, rb);
		glViewport(0, 0, w, h);
		glUseProgram(prog_ext);
		glActiveTexture(GL_TEXTURE0);
		glBindTexture(GL_TEXTURE_EXTERNAL_OES, tex);
		glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
		glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
		static const float quad[] = { -1, -1, 1, -1, -1, 1, 1, 1 };
		glBindBuffer(GL_ARRAY_BUFFER, 0);
		glEnableVertexAttribArray(0);
		glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, quad);
		glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
		unsigned char *out = malloc((size_t)w * h * 4);
		glPixelStorei(GL_PACK_ALIGNMENT, 1);
		glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, out);
		int bad = 0, fx = -1, fy = -1, got = 0, want = 0;
		for (int y = 0; y < h; y++)
			for (int x = 0; x < w; x++) {
				int v = 16 + pattern(x, y) * 219 / 255;
				int e = yuv_expect(round ? 235 + 16 - v : v);
				const unsigned char *px = &out[((size_t)y * w + x) * 4];
				int worst = 0;
				for (int c = 0; c < 3; c++)
					if (abs((int)px[c] - e) > worst)
						worst = abs((int)px[c] - e);
				if (worst > 4) {
					if (!bad) {
						fx = x;
						fy = y;
						got = px[0];
						want = e;
					}
					bad++;
				}
			}
		if (bad)
			printf("yuv %dx%d round %d: BAD %d/%d pixels (first at %d,%d: got %d, want %d)\n", w, h, round, bad, w * h, fx,
			       fy, got, want);
		else
			printf("yuv %dx%d round %d: ok\n", w, h, round);
		free(out);
		glDeleteFramebuffers(1, &fbo);
		glDeleteRenderbuffers(1, &rb);
		if (round == 1) {
			glDeleteTextures(1, &tex);
			p_destroyImage(g_dpy, img);
		}
	}
	AHardwareBuffer_release(buf);
}

int main(int argc, char **argv)
{
	int mip_only = argc > 1 && !strcmp(argv[1], "mip");
	int ahbdraw = argc > 1 && !strcmp(argv[1], "ahbdraw");
	int yuv = argc > 1 && !strcmp(argv[1], "yuv");
	g_dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
	eglInitialize(g_dpy, NULL, NULL);
	if (argc > 1 && !strcmp(argv[1], "rdback")) {
		/* GPU で AHB に描いたものを CPU で読めるか (画面の写真: 最近使ったアプリのサムネイルなど)。RGBA と RGBX */
		EGLint cattr2[] = { EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT_KHR, EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_NONE };
		EGLConfig cfg2;
		EGLint n2 = 0;
		eglChooseConfig(g_dpy, cattr2, &cfg2, 1, &n2);
		EGLint ca[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
		EGLContext c2 = eglCreateContext(g_dpy, cfg2, EGL_NO_CONTEXT, ca);
		EGLint pa[] = { EGL_WIDTH, 16, EGL_HEIGHT, 16, EGL_NONE };
		EGLSurface s2 = eglCreatePbufferSurface(g_dpy, cfg2, pa);
		eglMakeCurrent(g_dpy, s2, s2, c2);
		p_getNativeClientBuffer = (PFNEGLGETNATIVECLIENTBUFFERANDROIDPROC)eglGetProcAddress("eglGetNativeClientBufferANDROID");
		p_createImage = (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
		p_imageTargetTexture = (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
		static const uint32_t fmts[] = { AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM, AHARDWAREBUFFER_FORMAT_R8G8B8X8_UNORM };
		for (int fi = 0; fi < 2; fi++)
			for (int round = 0; round < 2; round++) {
				AHardwareBuffer_Desc d = { 0 };
				d.width = 256;
				d.height = 128;
				d.layers = 1;
				d.format = fmts[fi];
				d.usage = AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT | AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE |
					  AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN;
				AHardwareBuffer *buf = NULL;
				if (AHardwareBuffer_allocate(&d, &buf)) {
					printf("rdback fmt %u: allocation failed\n", fmts[fi]);
					continue;
				}
				EGLint at[] = { EGL_IMAGE_PRESERVED_KHR, EGL_TRUE, EGL_NONE };
				EGLImageKHR im = p_createImage(g_dpy, EGL_NO_CONTEXT, EGL_NATIVE_BUFFER_ANDROID, p_getNativeClientBuffer(buf), at);
				GLuint t, fb;
				glGenTextures(1, &t);
				glBindTexture(GL_TEXTURE_2D, t);
				p_imageTargetTexture(GL_TEXTURE_2D, im);
				glGenFramebuffers(1, &fb);
				glBindFramebuffer(GL_FRAMEBUFFER, fb);
				glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t, 0);
				GLenum st = glCheckFramebufferStatus(GL_FRAMEBUFFER);
				glViewport(0, 0, 256, 128);
				if (round == 0)
					glClearColor(1.0f, 0.5f, 0.25f, 1.0f);
				else
					glClearColor(0.0f, 0.75f, 1.0f, 1.0f);
				glClear(GL_COLOR_BUFFER_BIT);
				glFinish();
				void *p = NULL;
				int lr = AHardwareBuffer_lock(buf, AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN, -1, NULL, &p);
				unsigned char *px = p;
				if (lr || !px)
					printf("rdback fmt %u round %d: lock failed %d (fbo 0x%x)\n", fmts[fi], round, lr, st);
				else
					printf("rdback fmt %u round %d: fbo 0x%x  cpu sees %d,%d,%d,%d (want %s)\n", fmts[fi], round, st, px[0], px[1], px[2],
					       px[3], round ? "0,191,255" : "255,128,64");
				AHardwareBuffer_unlock(buf, NULL);
				/* 同じバッファーを別の EGLImage でテクスチャとして読み、RGBA の描画面に描いて読み戻す
				 * (サムネイルを JPEG にするときの HWUI の写しや、ランチャーがサムネイルを描くときと同じ) */
				{
					static GLuint sprog;
					if (!sprog)
						sprog = program("#version 300 es\nprecision mediump float;\nuniform sampler2D t; in vec2 uv; out vec4 o;\n"
								"void main() { o = texture(t, uv); }\n");
					EGLImageKHR im2 = p_createImage(g_dpy, EGL_NO_CONTEXT, EGL_NATIVE_BUFFER_ANDROID, p_getNativeClientBuffer(buf), at);
					GLuint t2, rb2, fb2;
					glGenTextures(1, &t2);
					glBindTexture(GL_TEXTURE_2D, t2);
					p_imageTargetTexture(GL_TEXTURE_2D, im2);
					glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
					glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
					glGenRenderbuffers(1, &rb2);
					glBindRenderbuffer(GL_RENDERBUFFER, rb2);
					glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 256, 128);
					glGenFramebuffers(1, &fb2);
					glBindFramebuffer(GL_FRAMEBUFFER, fb2);
					glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, rb2);
					glClearColor(0, 0, 0, 0);
					glClear(GL_COLOR_BUFFER_BIT);
					glUseProgram(sprog);
					static const float q[] = { -1, -1, 1, -1, -1, 1, 1, 1 };
					glBindBuffer(GL_ARRAY_BUFFER, 0);
					glEnableVertexAttribArray(0);
					glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, q);
					glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
					unsigned char o[4] = { 0 };
					glReadPixels(10, 10, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, o);
					printf("               sampled as a texture: %d,%d,%d,%d (err 0x%x)\n", o[0], o[1], o[2], o[3], glGetError());
					glDeleteFramebuffers(1, &fb2);
					glDeleteRenderbuffers(1, &rb2);
					glDeleteTextures(1, &t2);
				}
				glDeleteFramebuffers(1, &fb);
				glDeleteTextures(1, &t);
				AHardwareBuffer_release(buf);
			}
		return 0;
	}
	if (argc > 1 && !strcmp(argv[1], "configs")) {
		/* EGL の設定の一覧 (GLSurfaceView の既定は R8 G8 B8 A0 + 深度 16 以上をちょうどで探す) */
		EGLConfig all[256];
		EGLint n = 0;
		eglGetConfigs(g_dpy, all, 256, &n);
		printf("%d configs\n", n);
		for (int i = 0; i < n; i++) {
			EGLint r, g, b, al, dp, st, vis, st_type, rt, cav;
			eglGetConfigAttrib(g_dpy, all[i], EGL_RED_SIZE, &r);
			eglGetConfigAttrib(g_dpy, all[i], EGL_GREEN_SIZE, &g);
			eglGetConfigAttrib(g_dpy, all[i], EGL_BLUE_SIZE, &b);
			eglGetConfigAttrib(g_dpy, all[i], EGL_ALPHA_SIZE, &al);
			eglGetConfigAttrib(g_dpy, all[i], EGL_DEPTH_SIZE, &dp);
			eglGetConfigAttrib(g_dpy, all[i], EGL_STENCIL_SIZE, &st);
			eglGetConfigAttrib(g_dpy, all[i], EGL_NATIVE_VISUAL_ID, &vis);
			eglGetConfigAttrib(g_dpy, all[i], EGL_SURFACE_TYPE, &st_type);
			eglGetConfigAttrib(g_dpy, all[i], EGL_RENDERABLE_TYPE, &rt);
			eglGetConfigAttrib(g_dpy, all[i], EGL_CONFIG_CAVEAT, &cav);
			printf("  %3d: rgba %d%d%d%d depth %2d stencil %d visual 0x%x surface 0x%x renderable 0x%x caveat 0x%x\n", i, r, g, b,
			       al, dp, st, vis, st_type, rt, cav);
		}
		return 0;
	}
	EGLint cattr[] = { EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT_KHR, EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
			   EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE };
	EGLConfig cfg;
	EGLint n = 0;
	if (!eglChooseConfig(g_dpy, cattr, &cfg, 1, &n) || n < 1) {
		fprintf(stderr, "no EGL config\n");
		return 1;
	}
	EGLint ctxattr[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
	EGLContext ctx = eglCreateContext(g_dpy, cfg, EGL_NO_CONTEXT, ctxattr);
	EGLint pattr[] = { EGL_WIDTH, 16, EGL_HEIGHT, 16, EGL_NONE };
	EGLSurface surf = eglCreatePbufferSurface(g_dpy, cfg, pattr);
	if (!eglMakeCurrent(g_dpy, surf, surf, ctx)) {
		fprintf(stderr, "eglMakeCurrent failed 0x%x\n", eglGetError());
		return 1;
	}
	printf("GL_RENDERER: %s\nGL_VERSION: %s\n", glGetString(GL_RENDERER), glGetString(GL_VERSION));
	p_getNativeClientBuffer = (PFNEGLGETNATIVECLIENTBUFFERANDROIDPROC)eglGetProcAddress("eglGetNativeClientBufferANDROID");
	p_createImage = (PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
	p_destroyImage = (PFNEGLDESTROYIMAGEKHRPROC)eglGetProcAddress("eglDestroyImageKHR");
	p_imageTargetTexture = (PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
	g_prog = program("#version 300 es\nprecision mediump float;\nuniform sampler2D t; in vec2 uv; out vec4 o;\n"
			 "void main() { o = texture(t, uv); }\n");
	g_prog_a = program("#version 300 es\nprecision mediump float;\nuniform sampler2D t; in vec2 uv; out vec4 o;\n"
			   "void main() { o = vec4(texture(t, uv).a, 0.0, 0.0, 1.0); }\n");
	if (yuv) {
		GLuint prog_ext = program("#version 300 es\n#extension GL_OES_EGL_image_external_essl3 : require\n"
					  "precision mediump float;\nuniform samplerExternalOES t; in vec2 uv; out vec4 o;\n"
					  "void main() { o = texture(t, uv); }\n");
		static const int ys[][2] = { { 384, 480 }, { 320, 240 }, { 176, 144 }, { 1280, 720 } };
		for (size_t i = 0; i < sizeof ys / sizeof ys[0]; i++)
			test_yuv(ys[i][0], ys[i][1], prog_ext);
		return 0;
	}
	if (ahbdraw) {
		GLuint prog_ext = program("#version 300 es\n#extension GL_OES_EGL_image_external_essl3 : require\n"
					  "precision mediump float;\nuniform samplerExternalOES t; in vec2 uv; out vec4 o;\n"
					  "void main() { o = texture(t, uv); }\n");
		static const int as[][2] = { { 81, 72 }, { 81, 45 }, { 128, 72 }, { 192, 72 }, { 64, 48 } };
		for (size_t i = 0; i < sizeof as / sizeof as[0]; i++)
			test_ahb_draw(as[i][0], as[i][1], prog_ext);
		return 0;
	}
	static const int msz[][3] = { { 128, 128, 48 }, { 192, 192, 72 }, { 144, 144, 72 }, { 200, 200, 72 }, { 96, 96, 72 } };
	for (size_t i = 0; i < sizeof msz / sizeof msz[0]; i++) {
		test_mip(msz[i][0], msz[i][1], msz[i][2], 1, "mip");
		test_mip(msz[i][0], msz[i][1], msz[i][2], 0, "mip");
	}
	if (mip_only)
		return 0;
	static const int sizes[][2] = { { 37, 29 }, { 64, 64 }, { 96, 96 }, { 80, 80 } };
	for (size_t i = 0; i < sizeof sizes / sizeof sizes[0]; i++) {
		int w = sizes[i][0], h = sizes[i][1];
		test_gl(GL_R8, GL_RED, 1, 0, 0, w, h, "gl-r8");
		test_gl(GL_ALPHA, GL_ALPHA, 1, 0, 1, w, h, "gl-alpha8");
		test_gl(GL_LUMINANCE, GL_LUMINANCE, 1, 0, 0, w, h, "gl-lum8");
		test_gl(GL_RGBA8, GL_RGBA, 4, 0, 0, w, h, "gl-rgba8");
		if (p_getNativeClientBuffer && p_createImage && p_imageTargetTexture) {
			test_ahb(AHARDWAREBUFFER_FORMAT_R8_UNORM, GL_RED, 1, 0, w, h, "ahb-r8");
			test_ahb(AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM, GL_RGBA, 4, 0, w, h, "ahb-rgba8");
		}
	}
	return 0;
}
