/*
 * libcolorosx86.so : ColorOS の Java フレームワークを AOSP x86_64 のネイティブ部分の上で動かすための補助ライブラリ
 * (個人の実験用。x86_64 Android (bionic) 向けに gcc で -nostdlib ビルドする: 72_build_colorosx86.sh)
 *
 *  1. JNI の RegisterNatives の差し替え (zygote に LD_PRELOAD で読み込む)
 *     AOSP の libandroid_runtime / libandroid_servers は native メソッドの登録に 1 つでも失敗すると abort する
 *     (jniRegisterNativeMethods はヘッダ内の inline 関数なので、名前では横取りできない)。
 *     ColorOS は AOSP のクラスを一部書き換えているので (例: SurfaceControl.nativeMirrorSurface)、
 *     ART の JNI 関数表を差し替え、失敗したら 1 つずつ登録し直して合わないものだけ飛ばす。
 *     差し替えは libandroid_runtime の startReg が最初に呼ぶ androidSetCreateThreadFunc (libutils) を横取りして行う。
 *     あわせて、その時点で見えるクラスに OPPO 独自 native メソッドの空実装を登録する
 *     (zygote = ブートクラスパス、以後は新しいクラスローダーが登録を始めたとき = system_server など)。
 *  2. JNI_OnLoad : OPPO 独自ライブラリの名前で置いたコピーが System.loadLibrary されたときも同じ登録をする。
 *  3. Java_* シンボル : 登録が届かなかった場合に ART が名前で探しに来たときの受け皿。
 *  4. NativeBridgeItf : アプリの arm64 用 JNI ライブラリを「読み込んだことにする」ネイティブブリッジ。
 *     命令の翻訳はしない。要求されたシンボルはすべて 0 / null を返す関数に結び付ける。
 *
 *  空実装は戻り値の型に合わせて 0 / false / null / 空配列 を返し、呼ばれた最初の 1 回だけ logcat に出す
 *  (タグ colorosx86)。
 */
#include <stddef.h>
#include <stdint.h>

/* ---- bionic (ヘッダは使わず宣言だけ: glibc のヘッダと ABI が混ざらないように) ---- */
extern int __android_log_print(int prio, const char* tag, const char* fmt, ...);
extern int getpid(void);
extern const char* getprogname(void);
extern int strcmp(const char* a, const char* b);
extern int strncmp(const char* a, const char* b, size_t n);
extern char* strstr(const char* h, const char* n);
typedef struct {
  const char* dli_fname;
  void* dli_fbase;
  const char* dli_sname;
  void* dli_saddr;
} Dl_info;
extern int dladdr(const void* addr, Dl_info* info);
extern void* dlsym(void* handle, const char* sym);
extern void* dlopen(const char* name, int flags);
typedef struct DIR DIR;
struct dirent {
  uint64_t d_ino;
  int64_t d_off;
  unsigned short d_reclen;
  unsigned char d_type;
  char d_name[256];
};
extern DIR* opendir(const char* path);
extern struct dirent* readdir(DIR* d);
extern int closedir(DIR* d);
extern int get_nprocs_conf(void);
extern int sched_getaffinity(int pid, size_t setsize, void* set);
extern int sched_setaffinity(int pid, size_t setsize, const void* set);
extern void* calloc(size_t n, size_t size);
extern void free(void* p);
extern int usleep(unsigned int usec);
struct cx_timespec {
  long tv_sec, tv_nsec;
};
extern int clock_gettime(int clk, struct cx_timespec* ts);
extern int pthread_create(long* thread, const void* attr, void* (*fn)(void*), void* arg);
extern int pthread_detach(long thread);
#define RTLD_NEXT ((void*)-1L)
#define RTLD_NOW 2
#define RTLD_NOLOAD 4
/* ELF (dl_iterate_phdr で libart.so の動的シンボル表を引くのに使う) */
typedef struct {
  uint32_t p_type, p_flags;
  uint64_t p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, p_align;
} Elf64_Phdr;
typedef struct {
  int64_t d_tag;
  uint64_t d_val;
} Elf64_Dyn;
typedef struct {
  uint32_t st_name;
  uint8_t st_info, st_other;
  uint16_t st_shndx;
  uint64_t st_value, st_size;
} Elf64_Sym;
struct dl_phdr_info {
  uint64_t dlpi_addr;
  const char* dlpi_name;
  const Elf64_Phdr* dlpi_phdr;
  uint16_t dlpi_phnum;
};
extern int dl_iterate_phdr(int (*cb)(struct dl_phdr_info*, size_t, void*), void* data);

#define TAG "colorosx86"
#define LOGI(...) __android_log_print(4, TAG, __VA_ARGS__)
#define LOGW(...) __android_log_print(5, TAG, __VA_ARGS__)
#define EXPORT __attribute__((visibility("default")))
#define HIDDEN __attribute__((visibility("hidden")))

/* ---- JNI (関数表の番号は JNI 仕様の Interface Function Table のとおり) ---- */
typedef int32_t jint;
typedef int32_t jsize;
typedef void* jobject;
typedef jobject jclass;
typedef jobject jarray;
typedef struct {
  const char* name;
  const char* signature;
  void* fnPtr;
} JNINativeMethod;
typedef void* const* JNIEnv; /* JNIEnv* env について (*env)[i] が i 番目の JNI 関数 */
typedef void* const* JavaVM; /* JavaVM* vm について (*vm)[i] が i 番目の呼び出しインターフェース関数 */
#define JNI_OK 0
#define JNI_VERSION_1_6 0x00010006

#define JFN(env, i, T) ((T)((*(env))[i]))
#define J_FindClass(e, n) JFN(e, 6, jclass (*)(JNIEnv*, const char*))(e, n)
#define J_ExceptionOccurred(e) JFN(e, 15, jobject (*)(JNIEnv*))(e)
#define J_ExceptionClear(e) JFN(e, 17, void (*)(JNIEnv*))(e)
#define J_IsInstanceOf(e, o, c) JFN(e, 32, uint8_t (*)(JNIEnv*, jobject, jclass))(e, o, c)
#define J_NewGlobalRef(e, o) JFN(e, 21, jobject (*)(JNIEnv*, jobject))(e, o)
#define J_DeleteLocalRef(e, o) JFN(e, 23, void (*)(JNIEnv*, jobject))(e, o)
#define J_IsSameObject(e, a, b) JFN(e, 24, uint8_t (*)(JNIEnv*, jobject, jobject))(e, a, b)
#define J_GetMethodID(e, c, n, s) JFN(e, 33, void* (*)(JNIEnv*, jclass, const char*, const char*))(e, c, n, s)
#define J_GetFieldID(e, c, n, s) JFN(e, 94, void* (*)(JNIEnv*, jclass, const char*, const char*))(e, c, n, s)
#define J_GetLongField(e, o, f) JFN(e, 101, int64_t (*)(JNIEnv*, jobject, void*))(e, o, f)
#define J_CallObjectMethod(e, o, m) JFN(e, 34, jobject (*)(JNIEnv*, jobject, void*, ...))(e, o, m)
#define J_NewObjectArray(e, n, c, i) JFN(e, 172, jobject (*)(JNIEnv*, jsize, jclass, jobject))(e, n, c, i)
#define J_NewPrimArray(e, idx, n) JFN(e, idx, jarray (*)(JNIEnv*, jsize))(e, n) /* 175..182 */
#define J_GetArrayLength(e, a) JFN(e, 171, jsize (*)(JNIEnv*, jobject))(e, a)
#define J_GetByteArrayRegion(e, a, s, n, b) JFN(e, 200, void (*)(JNIEnv*, jobject, jsize, jsize, void*))(e, a, s, n, b)
#define J_SetByteArrayRegion(e, a, s, n, b) JFN(e, 208, void (*)(JNIEnv*, jobject, jsize, jsize, const void*))(e, a, s, n, b)
#define J_NewStringUTF(e, s) JFN(e, 167, jobject (*)(JNIEnv*, const char*))(e, s)
#define J_GetStringUTFChars(e, s, c) JFN(e, 169, const char* (*)(JNIEnv*, jobject, uint8_t*))(e, s, c)
#define J_ReleaseStringUTFChars(e, s, u) JFN(e, 170, void (*)(JNIEnv*, jobject, const char*))(e, s, u)
#define J_ExceptionDescribe(e) JFN(e, 16, void (*)(JNIEnv*))(e)
#define J_NewObject2(e, c, m, a, b) JFN(e, 28, jobject (*)(JNIEnv*, jclass, void*, ...))(e, c, m, a, b)
#define J_CallObjectMethod1(e, o, m, a) JFN(e, 34, jobject (*)(JNIEnv*, jobject, void*, ...))(e, o, m, a)
#define J_GetStaticMethodID(e, c, n, s) JFN(e, 113, void* (*)(JNIEnv*, jclass, const char*, const char*))(e, c, n, s)
#define J_CallStaticObjectMethod0(e, c, m) JFN(e, 114, jobject (*)(JNIEnv*, jclass, void*, ...))(e, c, m)
#define J_CallStaticVoidMethod0(e, c, m) JFN(e, 141, void (*)(JNIEnv*, jclass, void*, ...))(e, c, m)
#define J_ExceptionCheck(e) JFN(e, 228, uint8_t (*)(JNIEnv*))(e)
#define J_GetEnv(vm, p, v) ((jint (*)(JavaVM*, void**, jint))((*(vm))[6]))(vm, p, v)
typedef int64_t jlong_t;
typedef union {
  uint8_t z;
  jint i;
  jlong_t j;
  float f;
  jobject l;
} jvalue;
#define J_DeleteGlobalRef(e, o) JFN(e, 22, void (*)(JNIEnv*, jobject))(e, o)
#define J_GetObjectField(e, o, f) JFN(e, 95, jobject (*)(JNIEnv*, jobject, void*))(e, o, f)
#define J_GetIntField(e, o, f) JFN(e, 100, jint (*)(JNIEnv*, jobject, void*))(e, o, f)
#define J_SetIntField(e, o, f, v) JFN(e, 109, void (*)(JNIEnv*, jobject, void*, jint))(e, o, f, v)
#define J_GetJavaVM(e, p) JFN(e, 219, jint (*)(JNIEnv*, JavaVM**))(e, p)
#define J_CallObjectMethodA(e, o, m, a) JFN(e, 36, jobject (*)(JNIEnv*, jobject, void*, const jvalue*))(e, o, m, a)
#define J_CallLongMethodA(e, o, m, a) JFN(e, 54, jlong_t (*)(JNIEnv*, jobject, void*, const jvalue*))(e, o, m, a)
#define J_CallVoidMethodA(e, o, m, a) JFN(e, 63, void (*)(JNIEnv*, jobject, void*, const jvalue*))(e, o, m, a)
#define J_CallStaticBooleanMethodA(e, c, m, a) JFN(e, 119, uint8_t (*)(JNIEnv*, jclass, void*, const jvalue*))(e, c, m, a)
#define J_CallStaticVoidMethodA(e, c, m, a) JFN(e, 143, void (*)(JNIEnv*, jclass, void*, const jvalue*))(e, c, m, a)
#define J_NewFloatArray(e, n) JFN(e, 181, jobject (*)(JNIEnv*, jsize))(e, n)
#define J_SetFloatArrayRegion(e, a, s, n, b) JFN(e, 213, void (*)(JNIEnv*, jobject, jsize, jsize, const float*))(e, a, s, n, b)
#define J_AttachDaemon(vm, p) ((jint (*)(JavaVM*, void**, void*))((*(vm))[7]))(vm, p, 0)
#define J_Detach(vm) ((jint (*)(JavaVM*))((*(vm))[5]))(vm)
#define JNI_TABLE_SIZE 233 /* JNINativeInterface の要素数 (予約 4 + 関数 229) */
typedef jint (*RegisterNatives_t)(JNIEnv*, jclass, const JNINativeMethod*, jint);

/* 元の (ART の) RegisterNatives。表を差し替えた後もこちらを直接呼ぶ (再帰しないように) */
static RegisterNatives_t cx_orig_RegisterNatives;
static jint cx_register(JNIEnv* env, jclass c, const JNINativeMethod* m, jint n) {
  RegisterNatives_t f = cx_orig_RegisterNatives ? cx_orig_RegisterNatives : JFN(env, 215, RegisterNatives_t);
  return f(env, c, m, n);
}

/* 71_gen_jni_stub.py が作る表: CX_NCLASSES, CX_NMETHODS, cx_classes[], cx_first[], cx_natives[] */
#include "cx_table.h"

/* cx_thunks.S: cx_natives[i] 用の 16 バイトの入口 (r11 に i を入れて cx_stub_dispatch へ) */
extern char cx_thunks[] HIDDEN;
extern char cx_zero[] HIDDEN; /* 何もせず 0 を返す */
#define CX_THUNK(i) ((void*)(cx_thunks + 16 * (size_t)(i)))

static uint8_t cx_hit[CX_NMETHODS];
static uint8_t cx_done[CX_NCLASSES];
static int cx_pending = CX_NCLASSES; /* まだ登録できていないクラスの数 */

/* 種類 10: OPPO だけのクラスのネイティブオブジェクトの代わり (中身は使われない。0 でないことだけが要る)
 * ただし AOSP の native に渡って、参照数つきの C++ オブジェクトとして扱われることがある。
 * 例: OplusRenderNodeAnimator.nCreateAnimator の戻り値は VirtualRefBasePtr に包まれ、AOSP の incStrong / decStrong が
 * 「先頭 = 仮想関数表、+8 = 参照数」として数を増減する。参照数が 1 -> 0 になると仮想デストラクタを呼ぶので、
 * 中身が 0 のままだと 0 番地付近を呼んで落ちる (SystemUI の FinalizerDaemon で SIGSEGV)。
 * そこで、仮想関数表は何もしない関数で埋め、+8 は 1 にならない値 (下の weakref を指すポインタ。RefBase の mRefs としても使える) にする */
static uint64_t cx_dummy_object[512] __attribute__((aligned(64)));
static void* cx_dummy_vtable[64];
static int cx_dummy_ready;
static uintptr_t cx_noop_ret0(void) { return 0; }
static void cx_init_dummy(void) {
  if (__atomic_load_n(&cx_dummy_ready, __ATOMIC_ACQUIRE)) return;
  for (int i = 0; i < 64; i++) cx_dummy_vtable[i] = (void*)&cx_noop_ret0;
  /* RefBase の weakref_impl として: mStrong, mWeak (int32)、mBase、mFlags。どちらの数も 1 に届かない大きさ */
  cx_dummy_object[256] = ((uint64_t)0x10000000 << 32) | 0x10000000u; /* 下位 4 バイト mStrong、上位 4 バイト mWeak */
  cx_dummy_object[257] = (uint64_t)(uintptr_t)cx_dummy_object;
  cx_dummy_object[1] = (uint64_t)(uintptr_t)&cx_dummy_object[256];
  cx_dummy_object[0] = (uint64_t)(uintptr_t)cx_dummy_vtable;
  __atomic_store_n(&cx_dummy_ready, 1, __ATOMIC_RELEASE);
}
/* 種類 11: NativeAllocationRegistry が GC 時に呼ぶ解放関数の代わり */
static void cx_noop_free(void* p) { (void)p; }

/* ---- OPPO 独自 native のうち、AOSP の機能で作り直したもの ---- */
typedef int64_t jlong;
/* AOSP の RenderEffect.nativeCreateBlurEffect(FFJI)J (libhwui が登録するときに捕まえる) */
static jlong (*cx_aosp_blur)(JNIEnv*, jclass, float, float, jlong, jint);
static float cx_clamp_radius(float r) { return r != r || r < 0 ? 0 : (r > 150 ? 150 : r); }
/* RenderEffect.nativeCreateKawaseBlurEffect(float radius, long input): OPPO の Kawase ぼかし -> AOSP のぼかし */
static jlong cx_kawase_blur(JNIEnv* env, jclass c, float radius, jlong input) {
  radius = cx_clamp_radius(radius);
  return cx_aosp_blur ? cx_aosp_blur(env, c, radius, radius, input, 0 /* CLAMP */) : 0;
}
/* RenderEffect.nativeCreateGradientBlurEffect(FFFFF III J): 段階的なぼかし -> 最初の値を半径にした一様なぼかし */
static jlong cx_gradient_blur(JNIEnv* env, jclass c, float r, float f2, float f3, float f4, float f5, jint i1,
                              jint i2, jint i3, jlong input) {
  (void)f2, (void)f3, (void)f4, (void)f5, (void)i1, (void)i2, (void)i3;
  r = cx_clamp_radius(r);
  return cx_aosp_blur ? cx_aosp_blur(env, c, r, r, input, 0) : 0;
}
/* android.os.Process の OPPO 追加分 (CPU の数・クラスタ・スレッドの CPU 割り当て) を Linux の機能で作る。
 * OPPO の UIFirst (TpdManager) はクラスタの先頭 CPU の表で「どのスレッドをどの CPU 群に置くか」を決める。
 * 4 つのクラスタの先頭を全部 0 にすると、クラスタ別の範囲は空・残り (0..CPU 数) が全 CPU になり、
 * スレッドを特定の仮想 CPU に縛らない (= 何もしない) 配置になる */
static jint cx_get_cpu_num(JNIEnv* env, jclass c) {
  (void)env, (void)c;
  int n = get_nprocs_conf();
  return n > 0 ? n : 1;
}
static jobject cx_get_cpu_clusters(JNIEnv* env, jclass c, jobject in) {
  (void)c, (void)in;
  return J_NewPrimArray(env, 179 /* NewIntArray */, 4);
}
static jobject cx_get_thread_affinity(JNIEnv* env, jclass c, jint tid) {
  (void)c;
  uint8_t mask[128] = {0};
  int bytes = (get_nprocs_conf() + 7) / 8;
  if (bytes < 1) bytes = 1;
  if (sched_getaffinity(tid, sizeof(mask), mask) != 0) bytes = 0;
  jobject a = J_NewPrimArray(env, 176 /* NewByteArray */, bytes);
  if (a && bytes) J_SetByteArrayRegion(env, a, 0, bytes, mask);
  return a;
}
static uint8_t cx_set_thread_affinity(JNIEnv* env, jclass c, jint tid, jobject arr) {
  (void)c;
  uint8_t mask[128] = {0};
  if (!arr) return 0;
  jsize len = J_GetArrayLength(env, arr);
  if (len > (jsize)sizeof(mask)) len = sizeof(mask);
  if (len <= 0) return 0;
  J_GetByteArrayRegion(env, arr, 0, len, mask);
  int any = 0;
  for (jsize i = 0; i < len; i++) any |= mask[i];
  return any && sched_setaffinity(tid, sizeof(mask), mask) == 0;
}

/* ---- 描画: OPPO の「なめらかな角丸 (スーパー楕円)」を AOSP の普通の角丸で描く ----
 * ColorOS のアイコンの切り抜き・フォルダや部品の背景・影の形はすべてこれで作られる。空実装のままだと
 * 切り抜きの形が空になり、アイコンが 1 つも描かれない。引数の並びは OPPO 版の末尾に滑らかさなどが足されたもの */
static void (*a_path_rr)(JNIEnv*, jclass, jlong, float, float, float, float, float, float, jint);  /* Path.nAddRoundRect(JFFFFFFI)V */
static void (*a_path_rr_arr)(JNIEnv*, jclass, jlong, float, float, float, float, jobject, jint);   /* Path.nAddRoundRect(JFFFF[FI)V */
static void (*a_canvas_rr)(JNIEnv*, jclass, jlong, float, float, float, float, float, float, jlong); /* BaseCanvas.nDrawRoundRect(JFFFFFFJ)V */
static uint8_t (*a_outline_rr)(jlong, jint, jint, jint, jint, float, float); /* RenderNode.nSetOutlineRoundRect (@CriticalNative) */
static void (*a_sc_blur)(JNIEnv*, jclass, jlong, jlong, jint);      /* SurfaceControl.nativeSetBackgroundBlurRadius(JJI)V */
static void (*a_sc_corner)(JNIEnv*, jclass, jlong, jlong, float);   /* SurfaceControl.nativeSetCornerRadius(JJF)V */
static jlong (*a_sc_mirror)(JNIEnv*, jclass, jlong);                /* SurfaceControl.nativeMirrorSurface(J)J (ColorOS 側に無い) */

static void cx_path_srr(JNIEnv* e, jclass c, jlong p, float l, float t, float r, float b, float rx, float ry, jint dir,
                        float smooth, uint8_t z) {
  (void)smooth, (void)z;
  if (a_path_rr) a_path_rr(e, c, p, l, t, r, b, rx, ry, dir);
}
static void cx_path_srr_arr(JNIEnv* e, jclass c, jlong p, float l, float t, float r, float b, jobject radii, jint dir,
                            float smooth, uint8_t z) {
  (void)smooth, (void)z;
  if (a_path_rr_arr) a_path_rr_arr(e, c, p, l, t, r, b, radii, dir);
}
static void cx_path_srr16(JNIEnv* e, jclass c, jlong p, float l, float t, float r, float b, float rx, float ry, jint dir,
                          float smooth) {
  (void)smooth;
  if (a_path_rr) a_path_rr(e, c, p, l, t, r, b, rx, ry, dir);
}
static void cx_path_srr16_arr(JNIEnv* e, jclass c, jlong p, float l, float t, float r, float b, jobject radii, jint dir,
                              float smooth) {
  (void)smooth;
  if (a_path_rr_arr) a_path_rr_arr(e, c, p, l, t, r, b, radii, dir);
}
static void cx_canvas_srr(JNIEnv* e, jclass c, jlong cv, float l, float t, float r, float b, float rx, float ry,
                          jlong paint, float smooth) {
  (void)smooth;
  if (a_canvas_rr) a_canvas_rr(e, c, cv, l, t, r, b, rx, ry, paint);
}
static uint8_t cx_outline_srr(jlong rn, jint l, jint t, jint r, jint b, float radius, float alpha, uint8_t z, float smooth) {
  (void)z, (void)smooth;
  return a_outline_rr ? a_outline_rr(rn, l, t, r, b, radius, alpha) : 0;
}
static void cx_sc_blur_custom(JNIEnv* e, jclass c, jlong tr, jlong sc, jint radius, jobject info) {
  (void)info;
  if (a_sc_blur) a_sc_blur(e, c, tr, sc, radius);
}
static void cx_sc_corner_ext(JNIEnv* e, jclass c, jlong tr, jlong sc, float radius, float r2, jint flags) {
  (void)r2, (void)flags;
  if (a_sc_corner) a_sc_corner(e, c, tr, sc, radius);
}
static jlong cx_sc_mirror2(JNIEnv* e, jclass c, jlong of, jlong extra) {
  (void)extra;
  return a_sc_mirror ? a_sc_mirror(e, c, of) : 0;
}

/* ---- OPPO の描画スレッド用アニメーション (android.view.OplusRenderNodeAnimator) ----
 * ColorOS は View の出し入れなどのアニメーションを、OPPO 版 libhwui の描画スレッドで動かす
 * (ステータスバーの時計・アイコンの表示、ロック解除時のアイコン、フォルダーのばね など)。
 * ネイティブが空のままだと、アニメーションが始まらず終わらない (時計が透明のまま残る)。そこで:
 *  - プロパティのアニメーション (nCreateAnimator(property, finalValue)): AOSP の RenderNodeAnimator の
 *    ネイティブ (登録時に捕まえたもの) で本物を作り、RenderNode に付けて描画スレッドで動かす
 *  - 値のアニメーション (nCreateValueAnimator) など: 自前のスレッドで約 16ms ごとに Java の callOnUpdated を呼ぶ。
 *    Java 側はこれで中の ValueAnimator を 1 コマ進める (pulseAnimationFrame)。続けて再描画を頼む
 *  - どちらも、開始遅れ + 長さが過ぎたら callOnUpdated(終了) と callOnFinished を呼ぶ
 * 返すポインタは VirtualRefBasePtr に包まれ、AOSP の incStrong / decStrong で数えられる
 * (先頭 = 仮想関数表、+8 = 参照数)。数が 0 になると仮想関数表の 1 番 (削除デストラクタ) が呼ばれるので、そこで片付ける */
#define CX_ANIM_MAGIC 0x43584e41u
struct cx_anim {
  void* const* vtable; /* +0 */
  int32_t count;       /* +8: LightRefBase の参照数 */
  uint32_t magic;      /* +12 */
  jobject listener;    /* Java の OplusRenderNodeAnimator (グローバル参照) */
  jlong real;          /* AOSP の RenderNodeAnimator (プロパティのアニメーションのとき) */
  int64_t duration_ms, delay_ms, start_ms;
  int state; /* 0 未開始, 1 動作中, 2 終了の指示あり, 3 終わった */
  int value; /* 1: 値のアニメーション */
  int64_t frame; /* 送ったコマ数 */
  struct cx_anim* next;
};
/* 捕まえる AOSP の native (android.graphics.animation.RenderNodeAnimator ほか) */
static jlong (*a_rna_create)(JNIEnv*, jclass, jint, float);
static void (*a_rna_set_start_value)(JNIEnv*, jclass, jlong, float);
static void (*a_rna_set_duration)(JNIEnv*, jclass, jlong, jlong);
static void (*a_rna_set_start_delay)(JNIEnv*, jclass, jlong, jlong);
static void (*a_rna_set_interpolator)(JNIEnv*, jclass, jlong, jlong);
static void (*a_rna_set_allow_async)(JNIEnv*, jclass, jlong, uint8_t);
static void (*a_rna_start)(JNIEnv*, jclass, jlong);
static void (*a_rna_end)(JNIEnv*, jclass, jlong);
static void (*a_rn_add_animator)(JNIEnv*, jclass, jlong, jlong);
static void (*a_vrb_inc)(JNIEnv*, jclass, jlong);
static void (*a_vrb_dec)(JNIEnv*, jclass, jlong);
static jlong (*a_lut_interp)(JNIEnv*, jclass, jobject); /* NativeInterpolatorFactory.createLutInterpolator([F)J */

static JavaVM* cx_vm;
static jclass cx_rna_cls;
static void *cx_mid_on_updated, *cx_mid_on_finished, *cx_mid_view_target, *cx_mid_total_duration, *cx_mid_post_inval;
static struct cx_anim* cx_running; /* 動作中の一覧 (cx_alock で守る) */
static int cx_alock, cx_tick_alive;
static void cx_lock(void) {
  while (__atomic_exchange_n(&cx_alock, 1, __ATOMIC_ACQUIRE)) __builtin_ia32_pause();
}
static void cx_unlock(void) { __atomic_store_n(&cx_alock, 0, __ATOMIC_RELEASE); }
static int64_t cx_uptime_ms(void) {
  struct cx_timespec ts = {0, 0};
  clock_gettime(1 /* CLOCK_MONOTONIC = SystemClock.uptimeMillis の元 */, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}
static JNIEnv* cx_env(void) {
  JNIEnv* e = 0;
  if (!cx_vm || J_GetEnv(cx_vm, (void**)&e, JNI_VERSION_1_6) != JNI_OK) return 0;
  return e;
}

static void cx_anim_destroy(struct cx_anim* a) {
  JNIEnv* e = cx_env();
  if (a->real && a_vrb_dec) a_vrb_dec(e, 0, a->real);
  if (a->listener && e) J_DeleteGlobalRef(e, a->listener);
  a->magic = 0;
  free(a);
}
static void cx_anim_dtor_complete(struct cx_anim* a) { (void)a; }
static void* const cx_anim_vtable[8] = {
    (void*)&cx_anim_dtor_complete, (void*)&cx_anim_destroy, (void*)&cx_noop_ret0, (void*)&cx_noop_ret0,
    (void*)&cx_noop_ret0,          (void*)&cx_noop_ret0,    (void*)&cx_noop_ret0, (void*)&cx_noop_ret0,
};
static void cx_anim_ref(struct cx_anim* a) { __atomic_add_fetch(&a->count, 1, __ATOMIC_RELAXED); }
static void cx_anim_unref(struct cx_anim* a) {
  if (__atomic_fetch_sub(&a->count, 1, __ATOMIC_ACQ_REL) == 1) cx_anim_destroy(a);
}
static struct cx_anim* cx_anim_new(int value) {
  struct cx_anim* a = (struct cx_anim*)calloc(1, sizeof(struct cx_anim));
  if (!a) return 0;
  a->vtable = cx_anim_vtable;
  a->magic = CX_ANIM_MAGIC;
  a->duration_ms = 300; /* AOSP の RenderNodeAnimator の既定 */
  a->value = value;
  return a;
}
static struct cx_anim* cx_anim_of(jlong p) {
  struct cx_anim* a = (struct cx_anim*)(uintptr_t)p;
  return (a && a->magic == CX_ANIM_MAGIC) ? a : 0;
}
static int cx_is_fake_ptr(jlong p) {
  return !p || (uintptr_t)p == (uintptr_t)cx_dummy_object || cx_anim_of(p) != 0;
}

/* 1 つの動作中アニメーションを 1 コマ進める (自前のスレッドで、Java につないだ状態で呼ぶ) */
static void cx_anim_tick(JNIEnv* e, struct cx_anim* a, int64_t now) {
  if (a->state == 3) return;
  int64_t t = now - a->start_ms - a->delay_ms;
  if (t < 0 && a->state != 2) return;
  int64_t play = t < 0 ? 0 : t;
  a->frame++;
  /* Java 側 (OplusRenderNodeAnimator.callOnUpdated(animator, frameTimeMs, frameNumber, flag)):
   * 値のアニメーションは、中のアニメーション (ValueAnimator / COUI のばね) を doFrame(frameTimeMs) で 1 コマ進め、
   * 終わったら (または動いていなければ) true を返す。終わりは Java が決めるので、それに従う (念のため 60 秒で打ち切る)。
   * プロパティのアニメーションは描画スレッドの本物が動くので、長さが過ぎたら終わり */
  int end = a->value ? (a->state == 2 && a->frame > 2) || play > 60000 : (a->state == 2 || play >= a->duration_ms);
  if (a->listener && cx_mid_on_updated) {
    jvalue args[4];
    args[0].l = a->listener;
    args[1].j = now;
    args[2].j = a->frame;
    args[3].z = 0;
    uint8_t done = J_CallStaticBooleanMethodA(e, cx_rna_cls, cx_mid_on_updated, args);
    if (J_ExceptionCheck(e)) {
      J_ExceptionClear(e);
      done = 1;
    }
    if (a->value && done && a->frame > 1) end = 1;
    if (a->value && cx_mid_view_target && cx_mid_post_inval) {
      jobject v = J_CallObjectMethodA(e, a->listener, cx_mid_view_target, 0);
      if (J_ExceptionCheck(e)) J_ExceptionClear(e);
      if (v) {
        J_CallVoidMethodA(e, v, cx_mid_post_inval, 0);
        if (J_ExceptionCheck(e)) J_ExceptionClear(e);
        J_DeleteLocalRef(e, v);
      }
    }
  }
  if (!end) return;
  /* 終わりの印・一覧から外す・Java のオブジェクトを受け取る、をまとめて行う (別のスレッドの開始と重ならないように) */
  cx_lock();
  a->state = 3;
  struct cx_anim** pp = &cx_running;
  while (*pp && *pp != a) pp = &(*pp)->next;
  int was = *pp == a;
  if (was) *pp = a->next;
  /* 終わったら Java のオブジェクトを手放す (AOSP の AnimationListenerBridge と同じ。持ち続けると循環して GC されない) */
  jobject l = a->listener;
  a->listener = 0;
  cx_unlock();
  if (l && cx_mid_on_finished) {
    jvalue arg;
    arg.l = l;
    J_CallStaticVoidMethodA(e, cx_rna_cls, cx_mid_on_finished, &arg);
    if (J_ExceptionCheck(e)) J_ExceptionClear(e);
  }
  if (l) J_DeleteGlobalRef(e, l);
  if (was) cx_anim_unref(a); /* 一覧が持っていた分 */
}

static void* cx_anim_thread(void* arg) {
  (void)arg;
  JNIEnv* e = 0;
  if (!cx_vm || J_AttachDaemon(cx_vm, (void**)&e) != JNI_OK || !e) {
    __atomic_store_n(&cx_tick_alive, 0, __ATOMIC_RELEASE);
    return 0;
  }
  int idle = 0;
  for (;;) {
    struct cx_anim* snap[128];
    int n = 0;
    cx_lock();
    for (struct cx_anim* a = cx_running; a && n < 128; a = a->next) {
      cx_anim_ref(a);
      snap[n++] = a;
    }
    if (!n && ++idle > 40) { /* 0.6 秒ほど何も無ければ終わる (次の開始で作り直す) */
      cx_tick_alive = 0;
      cx_unlock();
      break;
    }
    if (n) idle = 0;
    cx_unlock();
    int64_t now = cx_uptime_ms();
    for (int i = 0; i < n; i++) cx_anim_tick(e, snap[i], now);
    for (int i = 0; i < n; i++) cx_anim_unref(snap[i]);
    usleep(16000);
  }
  J_Detach(cx_vm);
  return 0;
}

/* 以下、android.view.OplusRenderNodeAnimator の native (すべて static、通常の JNI) */
static jlong cx_rna_create_prop(JNIEnv* e, jclass c, jint property, float final_value) {
  struct cx_anim* a = cx_anim_new(0);
  if (!a) return 0;
  if (a_rna_create) {
    a->real = a_rna_create(e, c, property, final_value);
    if (a->real && a_vrb_inc) a_vrb_inc(e, c, a->real);
    else a->real = 0;
  }
  return (jlong)(uintptr_t)a;
}
/* ばねのアニメーション (OPPO: nCreateOplusRenderPropertyAnimator(property, finalPosition, stiffness, dampingRatio)):
 * AOSP にはばねが無いので、ばね (質量 1、硬さ k、減衰比 z) が 1 から 0 へ戻る動きを 1ms 刻みで計算し、
 * 進み具合 (0→1、行き過ぎあり) を約 60fps の表にした補間 (createLutInterpolator) と、収まるまでの時間を長さにして、
 * AOSP の本物のプロパティアニメーションとして描画スレッドで動かす (数学ライブラリを使わないよう数値計算にする) */
static float cx_sqrtf(float v) {
  if (!(v > 0)) return 0;
  float r = v > 1 ? v : 1;
  for (int i = 0; i < 24; i++) r = 0.5f * (r + v / r);
  return r;
}
static int cx_spring_lut(float k, float z, float* out, int max, int64_t* dur_ms) {
  if (!(k > 1)) k = 1;
  if (k > 10000) k = 10000;
  if (!(z > 0.05f)) z = 0.05f;
  if (z > 3) z = 3;
  float c = 2 * z * cx_sqrtf(k), x = 1, v = 0, dt = 0.001f;
  static const int LIMIT = 1500;
  float hist[1500];
  int filled = 0, settled = LIMIT;
  for (int t = 0; t < LIMIT; t++) {
    hist[t] = 1 - x;
    filled = t + 1;
    float a = -k * x - c * v;
    v += a * dt;
    x += v * dt;
    if ((x < 0 ? -x : x) < 0.002f && (v < 0 ? -v : v) < 0.05f) {
      settled = t + 1;
      break;
    }
  }
  if (settled < 60) settled = 60;
  int n = settled / 16 + 2;
  if (n > max) n = max;
  for (int i = 0; i < n; i++) {
    int ms = (int)((int64_t)i * (settled - 1) / (n - 1));
    out[i] = ms < filled ? hist[ms] : 1;
  }
  out[n - 1] = 1;
  *dur_ms = settled;
  return n;
}
static jlong cx_rna_create_spring(JNIEnv* e, jclass c, jint property, float final_pos, float stiffness, float damping) {
  jlong p = cx_rna_create_prop(e, c, property, final_pos);
  struct cx_anim* a = cx_anim_of(p);
  if (!a || !a->real) return p;
  float lut[100];
  int64_t dur = 300;
  int n = cx_spring_lut(stiffness, damping, lut, 100, &dur);
  a->duration_ms = dur;
  if (a_rna_set_duration) a_rna_set_duration(e, c, a->real, dur);
  if (a_lut_interp && a_rna_set_interpolator) {
    jobject arr = J_NewFloatArray(e, n);
    if (arr) {
      J_SetFloatArrayRegion(e, arr, 0, n, lut);
      jlong ip = a_lut_interp(e, c, arr);
      J_DeleteLocalRef(e, arr);
      if (ip) a_rna_set_interpolator(e, c, a->real, ip);
    }
    if (J_ExceptionCheck(e)) J_ExceptionClear(e);
  }
  return p;
}
static jlong cx_rna_create_value(JNIEnv* e, jclass c) {
  (void)e, (void)c;
  return (jlong)(uintptr_t)cx_anim_new(1);
}
/* 中身の分からない OPPO 独自のもの (ばね・切り抜き・Surface): 開始と終了の通知だけ行う */
static jlong cx_rna_create_generic(JNIEnv* e, jclass c) {
  (void)e, (void)c;
  return (jlong)(uintptr_t)cx_anim_new(0);
}
static void cx_rna_set_listener(JNIEnv* e, jclass c, jlong p, jobject listener) {
  struct cx_anim* a = cx_anim_of(p);
  if (!a) return;
  if (!cx_vm) J_GetJavaVM(e, &cx_vm);
  if (!cx_rna_cls && c) {
    cx_rna_cls = (jclass)J_NewGlobalRef(e, c);
    cx_mid_on_updated = J_GetStaticMethodID(e, c, "callOnUpdated", "(Landroid/view/OplusRenderNodeAnimator;JJZ)Z");
    if (J_ExceptionCheck(e)) J_ExceptionClear(e);
    cx_mid_on_finished = J_GetStaticMethodID(e, c, "callOnFinished", "(Landroid/view/OplusRenderNodeAnimator;)V");
    if (J_ExceptionCheck(e)) J_ExceptionClear(e);
    cx_mid_view_target = J_GetMethodID(e, c, "getViewTarget", "()Landroid/view/View;");
    if (J_ExceptionCheck(e)) J_ExceptionClear(e);
    cx_mid_total_duration = J_GetMethodID(e, c, "getTotalDuration", "()J");
    if (J_ExceptionCheck(e)) J_ExceptionClear(e);
    jclass v = J_FindClass(e, "android/view/View");
    if (v) {
      cx_mid_post_inval = J_GetMethodID(e, v, "postInvalidateOnAnimation", "()V");
      if (J_ExceptionCheck(e)) J_ExceptionClear(e);
      J_DeleteLocalRef(e, v);
    } else {
      J_ExceptionClear(e);
    }
  }
  jobject g = listener ? J_NewGlobalRef(e, listener) : 0;
  cx_lock();
  jobject old = a->listener;
  a->listener = g;
  cx_unlock();
  if (old) J_DeleteGlobalRef(e, old);
}
static void cx_rna_set_duration(JNIEnv* e, jclass c, jlong p, jlong d) {
  struct cx_anim* a = cx_anim_of(p);
  if (!a) return;
  a->duration_ms = d < 0 ? 0 : d;
  if (a->real && a_rna_set_duration) a_rna_set_duration(e, c, a->real, d);
}
static jlong cx_rna_get_duration(JNIEnv* e, jclass c, jlong p) {
  (void)e, (void)c;
  struct cx_anim* a = cx_anim_of(p);
  return a ? a->duration_ms : 0;
}
static void cx_rna_set_start_delay(JNIEnv* e, jclass c, jlong p, jlong d) {
  struct cx_anim* a = cx_anim_of(p);
  if (!a) return;
  a->delay_ms = d < 0 ? 0 : d;
  if (a->real && a_rna_set_start_delay) a_rna_set_start_delay(e, c, a->real, d);
}
static void cx_rna_set_start_value(JNIEnv* e, jclass c, jlong p, float v) {
  struct cx_anim* a = cx_anim_of(p);
  if (a && a->real && a_rna_set_start_value) a_rna_set_start_value(e, c, a->real, v);
}
static void cx_rna_set_interpolator(JNIEnv* e, jclass c, jlong p, jlong interp) {
  struct cx_anim* a = cx_anim_of(p);
  /* OPPO 独自の補間 (空実装のダミー) は渡さない。AOSP の補間 (NativeInterpolatorFactory) だけ */
  if (a && a->real && a_rna_set_interpolator && !cx_is_fake_ptr(interp)) a_rna_set_interpolator(e, c, a->real, interp);
}
static void cx_rna_set_allow_async(JNIEnv* e, jclass c, jlong p, uint8_t allow) {
  struct cx_anim* a = cx_anim_of(p);
  if (a && a->real && a_rna_set_allow_async) a_rna_set_allow_async(e, c, a->real, allow);
}
static void cx_rna_add_animator(JNIEnv* e, jclass c, jlong render_node, jlong p) {
  struct cx_anim* a = cx_anim_of(p);
  if (a && a->real && render_node && a_rn_add_animator) a_rn_add_animator(e, c, render_node, a->real);
}
static void cx_rna_start(JNIEnv* e, jclass c, jlong p) {
  struct cx_anim* a = cx_anim_of(p);
  if (!a) return;
  if (!cx_vm) J_GetJavaVM(e, &cx_vm);
  if (a->real && a_rna_start) a_rna_start(e, c, a->real);
  /* 値のアニメーションの開始遅れは Java 側 (中のアニメーション) が持つので、こちらでは待たない */
  if (a->value) a->delay_ms = 0;
  cx_lock();
  if (a->state == 1 || a->state == 2) {
    cx_unlock();
    return;
  }
  a->start_ms = cx_uptime_ms();
  a->state = 1;
  cx_anim_ref(a); /* 一覧が持つ分 */
  a->next = cx_running;
  cx_running = a;
  int need = !cx_tick_alive;
  if (need) cx_tick_alive = 1;
  cx_unlock();
  if (need) {
    long th = 0;
    if (pthread_create(&th, 0, cx_anim_thread, 0) == 0) pthread_detach(th);
    else __atomic_store_n(&cx_tick_alive, 0, __ATOMIC_RELEASE);
  }
}
static void cx_rna_end(JNIEnv* e, jclass c, jlong p) {
  struct cx_anim* a = cx_anim_of(p);
  if (!a) return;
  if (a->real && a_rna_end) a_rna_end(e, c, a->real);
  cx_lock();
  if (a->state == 1) a->state = 2;
  cx_unlock();
}

/* AOSP の native を、libhwui / libandroid_runtime が登録するときに名前と型で捕まえる (cls が 0 ならどのクラスでも) */
struct cx_cap {
  const char *name, *sig;
  void** slot;
  const char* cls;
};
static const struct cx_cap cx_caps[] = {
    {"nativeCreateBlurEffect", "(FFJI)J", (void**)&cx_aosp_blur, 0},
    {"nAddRoundRect", "(JFFFFFFI)V", (void**)&a_path_rr, 0},
    {"nAddRoundRect", "(JFFFF[FI)V", (void**)&a_path_rr_arr, 0},
    {"nDrawRoundRect", "(JFFFFFFJ)V", (void**)&a_canvas_rr, 0},
    {"nSetOutlineRoundRect", "(JIIIIFF)Z", (void**)&a_outline_rr, 0},
    {"nativeSetBackgroundBlurRadius", "(JJI)V", (void**)&a_sc_blur, 0},
    {"nativeSetCornerRadius", "(JJF)V", (void**)&a_sc_corner, 0},
    {"nativeMirrorSurface", "(J)J", (void**)&a_sc_mirror, 0},
#define RNA "android/graphics/animation/RenderNodeAnimator"
    {"nCreateAnimator", "(IF)J", (void**)&a_rna_create, RNA},
    {"nSetStartValue", "(JF)V", (void**)&a_rna_set_start_value, RNA},
    {"nSetDuration", "(JJ)V", (void**)&a_rna_set_duration, RNA},
    {"nSetStartDelay", "(JJ)V", (void**)&a_rna_set_start_delay, RNA},
    {"nSetInterpolator", "(JJ)V", (void**)&a_rna_set_interpolator, RNA},
    {"nSetAllowRunningAsync", "(JZ)V", (void**)&a_rna_set_allow_async, RNA},
    {"nStart", "(J)V", (void**)&a_rna_start, RNA},
    {"nEnd", "(J)V", (void**)&a_rna_end, RNA},
#undef RNA
    {"nAddAnimator", "(JJ)V", (void**)&a_rn_add_animator, "android/graphics/RenderNode"},
    {"nIncStrong", "(J)V", (void**)&a_vrb_inc, "com/android/internal/util/VirtualRefBasePtr"},
    {"nDecStrong", "(J)V", (void**)&a_vrb_dec, "com/android/internal/util/VirtualRefBasePtr"},
    {"createLutInterpolator", "([F)J", (void**)&a_lut_interp, "android/graphics/animation/NativeInterpolatorFactory"},
};

struct cx_impl {
  const char *cls, *name, *sig;
  void* fn;
};
static const struct cx_impl cx_impls[] = {
    {"android/graphics/Path", "nAddSmoothRoundRect", "(JFFFFFFIFZ)V", (void*)&cx_path_srr},
    {"android/graphics/Path", "nAddSmoothRoundRect", "(JFFFF[FIFZ)V", (void*)&cx_path_srr_arr},
    {"android/graphics/Path", "nAddSmoothRoundRect16", "(JFFFFFFIF)V", (void*)&cx_path_srr16},
    {"android/graphics/Path", "nAddSmoothRoundRect16", "(JFFFF[FIF)V", (void*)&cx_path_srr16_arr},
    {"android/graphics/BaseCanvas", "nDrawSmoothRoundRect", "(JFFFFFFJF)V", (void*)&cx_canvas_srr},
    {"android/graphics/BaseCanvas", "nDrawSmoothRoundRect16", "(JFFFFFFJF)V", (void*)&cx_canvas_srr},
    {"android/graphics/RenderNode", "nSetOutlineSmoothRoundRect", "(JIIIIFFZF)Z", (void*)&cx_outline_srr},
    {"android/graphics/RenderNode", "nSetOutlineSmoothRoundRect16", "(JIIIIFFZF)Z", (void*)&cx_outline_srr},
    {"android/view/SurfaceControl", "nativeSetBackgroundBlurRadiusCustomizedInfo", "(JJI[F)V", (void*)&cx_sc_blur_custom},
    {"android/view/SurfaceControl", "nativeSetCornerRadiusExt", "(JJFFI)V", (void*)&cx_sc_corner_ext},
    {"android/view/SurfaceControl", "nativeMirrorSurface", "(JJ)J", (void*)&cx_sc_mirror2},
    {"android/graphics/RenderEffect", "nativeCreateKawaseBlurEffect", "(FJ)J", (void*)&cx_kawase_blur},
    {"android/graphics/RenderEffect", "nativeCreateGradientBlurEffect", "(FFFFFIIIJ)J", (void*)&cx_gradient_blur},
    {"android/os/Process", "getCpuNum", "()I", (void*)&cx_get_cpu_num},
    {"android/os/Process", "getCpuClusters", "([I)[I", (void*)&cx_get_cpu_clusters},
    {"android/os/Process", "getThreadAffinity", "(I)[B", (void*)&cx_get_thread_affinity},
    {"android/os/Process", "setThreadAffinity", "(I[B)Z", (void*)&cx_set_thread_affinity},
#define ORNA "android/view/OplusRenderNodeAnimator"
#define SPRING "Lcom/oplus/view/OplusRenderNodeAnimator$SpringProperty;"
    {ORNA, "nCreateAnimator", "(IF)J", (void*)&cx_rna_create_prop},
    {ORNA, "nCreateValueAnimator", "()J", (void*)&cx_rna_create_value},
    {ORNA, "nCreateOplusRenderPropertyAnimator", "(IFFF)J", (void*)&cx_rna_create_spring},
    {ORNA, "nCreateOplusClipAnimator", "(" SPRING SPRING SPRING ")J", (void*)&cx_rna_create_generic},
    {ORNA, "nCreateOplusClipAnimatorA", "(" SPRING SPRING "F)J", (void*)&cx_rna_create_generic},
    {ORNA, "nCreateOplusClipAnimatorRA", "(" SPRING "FF)J", (void*)&cx_rna_create_generic},
    {ORNA, "nCreateSurfaceAnimator", "(JLjava/util/List;)J", (void*)&cx_rna_create_generic},
    {ORNA, "nSetListener", "(JLandroid/view/OplusRenderNodeAnimator;)V", (void*)&cx_rna_set_listener},
    {ORNA, "nSetDuration", "(JJ)V", (void*)&cx_rna_set_duration},
    {ORNA, "nGetDuration", "(J)J", (void*)&cx_rna_get_duration},
    {ORNA, "nSetStartDelay", "(JJ)V", (void*)&cx_rna_set_start_delay},
    {ORNA, "nSetStartValue", "(JF)V", (void*)&cx_rna_set_start_value},
    {ORNA, "nSetInterpolator", "(JJ)V", (void*)&cx_rna_set_interpolator},
    {ORNA, "nSetAllowRunningAsync", "(JZ)V", (void*)&cx_rna_set_allow_async},
    {ORNA, "nAddAnimator", "(JJ)V", (void*)&cx_rna_add_animator},
    {ORNA, "nStart", "(J)V", (void*)&cx_rna_start},
    {ORNA, "nEnd", "(J)V", (void*)&cx_rna_end},
    {ORNA, "nSetOutlineSmoothRoundRect", "(JIIIIFFZF)Z", (void*)&cx_outline_srr},
#undef SPRING
#undef ORNA
};
static void* cx_impl_for(int i) {
  const struct cx_native* m = &cx_natives[i];
  for (size_t k = 0; k < sizeof(cx_impls) / sizeof(cx_impls[0]); k++)
    if (!strcmp(cx_classes[m->cls], cx_impls[k].cls) && !strcmp(m->name, cx_impls[k].name) &&
        !strcmp(m->sig, cx_impls[k].sig))
      return cx_impls[k].fn;
  return 0;
}

/* 空実装の本体。cx_stub_dispatch から (番号, 第 1 引数) で呼ばれる。戻り値は rax にそのまま返る。
 * 第 1 引数は通常の JNI なら JNIEnv*。配列を返すメソッドは @CriticalNative になれないので、配列のときだけ使う。 */
HIDDEN uintptr_t cx_stub_hit(uint32_t idx, JNIEnv* env) {
  if (idx >= CX_NMETHODS) return 0;
  const struct cx_native* m = &cx_natives[idx];
  if (!cx_hit[idx]) {
    cx_hit[idx] = 1;
    LOGI("stub called: %s.%s%s [%s pid %d]", cx_classes[m->cls], m->name, m->sig, getprogname(), getpid());
  }
  if (m->ret >= 1 && m->ret <= 8) return (uintptr_t)J_NewPrimArray(env, 174 + m->ret, 0);
  if (m->ret == 9) {
    jclass s = J_FindClass(env, "java/lang/String");
    if (!s) {
      J_ExceptionClear(env);
      return 0;
    }
    jobject a = J_NewObjectArray(env, 0, s, 0);
    J_DeleteLocalRef(env, s);
    return (uintptr_t)a;
  }
  if (m->ret == 10) {
    cx_init_dummy();
    return (uintptr_t)cx_dummy_object;
  }
  if (m->ret == 11) return (uintptr_t)&cx_noop_free;
  return 0;
}

/* クラスのクラスローダー (ブートクラスローダーなら null)。取れなかったときは *err = 1 */
static void* cx_mid_getClassLoader;
static jobject cx_class_loader(JNIEnv* env, jclass c, int* err) {
  *err = 1;
  if (!cx_mid_getClassLoader) {
    jclass k = J_FindClass(env, "java/lang/Class");
    if (!k) {
      J_ExceptionClear(env);
      return 0;
    }
    cx_mid_getClassLoader = J_GetMethodID(env, k, "getClassLoader", "()Ljava/lang/ClassLoader;");
    J_DeleteLocalRef(env, k);
    if (!cx_mid_getClassLoader) {
      J_ExceptionClear(env);
      return 0;
    }
  }
  jobject cl = J_CallObjectMethod(env, c, cx_mid_getClassLoader);
  if (J_ExceptionCheck(env)) {
    J_ExceptionClear(env);
    return 0;
  }
  *err = 0;
  return cl;
}

/* ブートクラスローダーか。Android の Class.getClassLoader() はブートのクラスでも null ではなく
 * java.lang.BootClassLoader のインスタンスを返す */
static jclass cx_boot_loader_class;
static int cx_is_boot_loader(JNIEnv* env, jobject cl) {
  if (!cl) return 1;
  if (!cx_boot_loader_class) {
    jclass b = J_FindClass(env, "java/lang/BootClassLoader");
    if (!b) {
      J_ExceptionClear(env);
      return 0;
    }
    cx_boot_loader_class = (jclass)J_NewGlobalRef(env, b);
    J_DeleteLocalRef(env, b);
  }
  return J_IsInstanceOf(env, cl, cx_boot_loader_class) != 0;
}

/* ブート以外のクラスローダーが、表のクラスが入っていた ColorOS の jar / apk (src: "/services.jar|/SystemUI.apk") から
 * 読み込んでいるか。ローダーの toString() は "dalvik.system.PathClassLoader[DexPathList[[zip file "/system/framework/
 * services.jar", ...]" のように読み込み元を並べる。アプリが同じ名前のクラスを自分で持っていることがあり
 * (Play ストアの org.brotli.wrapper.common.CommonJNI、Google Play 開発者サービスの ukey2、androidx.graphics.path)、
 * そちらに空実装を登録すると本物の native が使われなくなる (Play ストアは Brotli の辞書の設定が「失敗」して、
 * アプリのダウンロードがすべてエラー 6400 になった)。調べられなかったときは 1 (以前と同じく登録する) */
static void* cx_mid_toString;
static int cx_loader_is_source(JNIEnv* env, jobject cl, const char* src) {
  if (!cx_mid_toString) {
    jclass o = J_FindClass(env, "java/lang/Object");
    if (!o) {
      J_ExceptionClear(env);
      return 1;
    }
    cx_mid_toString = J_GetMethodID(env, o, "toString", "()Ljava/lang/String;");
    J_DeleteLocalRef(env, o);
    if (!cx_mid_toString) {
      J_ExceptionClear(env);
      return 1;
    }
  }
  jobject s = J_CallObjectMethod(env, cl, cx_mid_toString);
  if (J_ExceptionCheck(env)) {
    J_ExceptionClear(env);
    return 1;
  }
  if (!s) return 1;
  const char* d = J_GetStringUTFChars(env, s, 0);
  int ok = 0;
  if (d) {
    char one[128];
    for (const char* p = src; *p && !ok;) {
      size_t n = 0;
      while (p[n] && p[n] != '|') n++;
      if (n && n < sizeof(one)) {
        for (size_t i = 0; i < n; i++) one[i] = p[i];
        one[n] = 0;
        if (strstr(d, one)) ok = 1;
      }
      p += n;
      if (*p == '|') p++;
    }
    J_ReleaseStringUTFChars(env, s, d);
  } else {
    J_ExceptionClear(env);
    ok = 1;
  }
  J_DeleteLocalRef(env, s);
  return ok;
}

/* 今の文脈 (クラスローダー) で見えるクラスに OPPO 独自 native の空実装を登録する。
 * skip_boot: ブートクラスローダーのクラス (Path, RenderNode など) には触らない。
 *   OPPO のライブラリ名で置いたコピーは別の実体として読み込まれ、AOSP の native を捕まえていない
 *   (a_path_rr などが 0)。そのコピーが登録し直すと、なめらかな角丸などが何もしない関数に置き換わり、
 *   アイコンの切り抜きの形が空になる。ブートのクラスは zygote で読み込んだ本体が登録済み。 */
static int cx_sweep(JNIEnv* env, const char* why, int skip_boot) {
  int classes = 0, methods = 0, skipped = 0, foreign = 0;
  for (int c = 0; c < CX_NCLASSES; c++) {
    if (cx_done[c]) continue;
    jclass k = J_FindClass(env, cx_classes[c]);
    if (!k) {
      J_ExceptionClear(env);
      continue;
    }
    int err;
    jobject cl = cx_class_loader(env, k, &err);
    int boot = !err && cx_is_boot_loader(env, cl);
    /* ブート以外のローダーのクラスは、ColorOS の元の jar / apk から来たものだけ (アプリが持つ同名のクラスには触らない。
     * 済みにもしないので、後で元の jar / apk を読むローダーが現れたらそちらで登録する) */
    if (!err && !boot && !cx_loader_is_source(env, cl, cx_class_src[c])) {
      if (cl) J_DeleteLocalRef(env, cl);
      J_DeleteLocalRef(env, k);
      foreign++;
      continue;
    }
    if (cl) J_DeleteLocalRef(env, cl);
    cx_done[c] = 1;
    cx_pending--;
    if (skip_boot && boot) {
      skipped++;
      J_DeleteLocalRef(env, k);
      continue;
    }
    classes++;
    for (int i = cx_first[c]; i < cx_first[c + 1]; i++) {
      void* impl = cx_impl_for(i);
      JNINativeMethod m = {cx_natives[i].name, cx_natives[i].sig, impl ? impl : CX_THUNK(i)};
      if (cx_register(env, k, &m, 1) == 0)
        methods++;
      else
        J_ExceptionClear(env);
    }
    J_DeleteLocalRef(env, k);
  }
  if (classes || skipped || foreign)
    LOGI("%s: %d OPPO native stubs in %d classes (%d boot classes left to the zygote copy, %d same-name classes of "
         "other apps left alone) [%s pid %d]", why, methods, classes, skipped, foreign, getprogname(), getpid());
  return methods;
}

/* ---- system_server に Java の補助 (/system/framework/coloros-x86-helper.jar) を読み込んで install() を呼ぶ ----
 * OPPO のサービスのスレッドで例外が出ても system_server ごと落ちないようにする (Helper.java) */
static int cx_helper_loaded;
static void cx_jcheck(JNIEnv* env, const char* what) {
  if (J_ExceptionCheck(env)) {
    LOGW("helper: %s failed", what);
    J_ExceptionDescribe(env);
    J_ExceptionClear(env);
  }
}
static void cx_load_helper(JNIEnv* env) {
  if (cx_helper_loaded) return;
  cx_helper_loaded = 1;
  jclass clc = J_FindClass(env, "java/lang/ClassLoader");
  jclass pcl = J_FindClass(env, "dalvik/system/PathClassLoader");
  if (!clc || !pcl) {
    J_ExceptionClear(env);
    return;
  }
  void* getsys = J_GetStaticMethodID(env, clc, "getSystemClassLoader", "()Ljava/lang/ClassLoader;");
  void* init = J_GetMethodID(env, pcl, "<init>", "(Ljava/lang/String;Ljava/lang/ClassLoader;)V");
  void* load = J_GetMethodID(env, clc, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;");
  if (!getsys || !init || !load) {
    cx_jcheck(env, "method lookup");
    return;
  }
  jobject parent = J_CallStaticObjectMethod0(env, clc, getsys);
  jobject path = J_NewStringUTF(env, "/system/framework/coloros-x86-helper.jar");
  jobject loader = J_NewObject2(env, pcl, init, path, parent);
  cx_jcheck(env, "PathClassLoader");
  if (!loader) return;
  jobject name = J_NewStringUTF(env, "com.coloros.x86.Helper");
  jclass helper = (jclass)J_CallObjectMethod1(env, loader, load, name);
  cx_jcheck(env, "loadClass");
  if (!helper) return;
  void* install = J_GetStaticMethodID(env, helper, "install", "()V");
  if (install) J_CallStaticVoidMethod0(env, helper, install);
  cx_jcheck(env, "install");
  /* loader はプロセスが終わるまで使うので、グローバル参照で残す */
  J_NewGlobalRef(env, loader);
  J_NewGlobalRef(env, helper);
  LOGI("helper loaded [%s pid %d]", getprogname(), getpid());
}

/* ---- 1. 失敗しても止まらない RegisterNatives ---- */
static jobject cx_loaders[32]; /* 空実装の登録を試したクラスローダー (グローバル参照) */
static int cx_nloaders;

/* 初めて見るクラスローダーのクラスに登録が来たら、その文脈で見える OPPO クラスにも空実装を登録する。
 * (system_server では libandroid_servers の JNI_OnLoad がサービス側のクラスローダーで最初に登録する) */
static void cx_sweep_if_new_loader(JNIEnv* env, jclass c) {
  if (cx_pending <= 0 || cx_nloaders >= 32) return;
  int err;
  jobject cl = cx_class_loader(env, c, &err);
  if (err) return;
  if (cx_is_boot_loader(env, cl)) { /* ブートクラスローダー: zygote で済んでいる */
    if (cl) J_DeleteLocalRef(env, cl);
    return;
  }
  for (int i = 0; i < cx_nloaders; i++) {
    if (J_IsSameObject(env, cl, cx_loaders[i])) {
      J_DeleteLocalRef(env, cl);
      return;
    }
  }
  cx_loaders[cx_nloaders++] = J_NewGlobalRef(env, cl);
  J_DeleteLocalRef(env, cl);
  cx_sweep(env, "new class loader", 0);
}

/* zygote は fork のたびに、開いているファイルが許可リストにあるか調べ、無ければ abort する。
 * AOSP のリストは /product/overlay などだけで、ColorOS (OPPO 版の libandroid_runtime) が足している
 * /my_* (地域別の RRO など) が無い。AOSP にも実行時に足す口 (Zygote.nativeAllowFileAcrossFork) があるので、
 * その native 関数を登録時に捕まえて /my_* の .apk / .jar を全部足す。 */
typedef void (*allow_fn_t)(JNIEnv*, jclass, jobject);
static int cx_allow_count;
static void cx_allow_tree(JNIEnv* env, allow_fn_t fn, char* path, size_t len, int depth, int all) {
  if (depth > 10) return;
  DIR* d = opendir(path);
  if (!d) return;
  struct dirent* e;
  while ((e = readdir(d)) != 0) {
    const char* n = e->d_name;
    if (n[0] == '.' && (n[1] == 0 || (n[1] == '.' && n[2] == 0))) continue;
    size_t nl = 0;
    while (n[nl]) nl++;
    if (len + 1 + nl + 1 > 1024) continue;
    path[len] = '/';
    for (size_t i = 0; i <= nl; i++) path[len + 1 + i] = n[i];
    if (e->d_type == 4 /* DT_DIR */) {
      cx_allow_tree(env, fn, path, len + 1 + nl, depth + 1, all);
    } else if (e->d_type == 8 /* DT_REG */ &&
               (all || (nl > 4 && (!strcmp(n + nl - 4, ".apk") || !strcmp(n + nl - 4, ".jar"))))) {
      jobject s = J_NewStringUTF(env, path);
      if (s) {
        fn(env, 0, s);
        J_DeleteLocalRef(env, s);
        cx_allow_count++;
      } else {
        J_ExceptionClear(env);
      }
    }
    path[len] = 0;
  }
  closedir(d);
}
static void cx_allow_my_partitions(JNIEnv* env, allow_fn_t fn) {
  /* my_* と ColorOS のフレームワーク置き場 (oplus-framework-res.apk など) は全ファイル。
   * MediaTek の機種 (Find X9 など) のフレームワークは zygote で mediatek-res.apk を開いたままにする (2026-12-04) */
  static const char* const roots[] = {"/my_product",      "/my_stock",           "/my_region",         "/my_heytap",
                                      "/my_bigball",      "/my_carrier",         "/my_engineering",    "/my_manifest",
                                      "/my_company",      "/my_preload",         "/special_preload",   "/system/framework",
                                      "/system_ext/framework", "/product/framework", "/system_ext/opex", "/system_ext/oplus",
                                      "/system_ext/oplusex", "/system_ext/app/mediatek-res", "/system/app/mediatek-res"};
  char path[1024];
  for (size_t r = 0; r < sizeof(roots) / sizeof(roots[0]); r++) {
    size_t l = 0;
    while (roots[r][l]) {
      path[l] = roots[r][l];
      l++;
    }
    path[l] = 0;
    cx_allow_tree(env, fn, path, l, 0, 1);
  }
  LOGI("zygote fd allowlist: added %d files (/my_*, framework dirs) [%s pid %d]", cx_allow_count, getprogname(), getpid());
}

/* BinderProxy.transactNative の包み。ColorOS の Java は OPPO 版の SurfaceFlinger などにだけある独自の
 * トランザクション番号を送ってくる。AOSP のサービスは知らない番号を PERMISSION_DENIED で返し、Java では
 * SecurityException になってその場で system_server ごと落ちる。AOSP の番号 (AIDL の連番 / SurfaceFlinger の
 * 1000..1047) より大きい番号でそうなったときは「空の返事」として扱う (Parcel を読むと 0 / null が返る) */
typedef uint8_t (*transact_fn_t)(JNIEnv*, jobject, jint, jobject, jobject, jint);
static transact_fn_t cx_orig_transact;
static jclass cx_security_exception;
static int32_t cx_rejected_codes[64];
static int cx_nrejected;

/* 送る Parcel の先頭のインターフェース名 (writeInterfaceToken: strict mode, work source, 'SYST', String16) から、
 * 番号の読み替えが要るインターフェース (サーバーが AOSP のネイティブ: installd / vold など) かどうかを見る */
static void* cx_parcel_fid;                                  /* android.os.Parcel.mNativePtr */
static const uint8_t* (*cx_parcel_data)(const void* parcel); /* android::Parcel::data() const */
static size_t (*cx_parcel_size)(const void* parcel);         /* android::Parcel::dataSize() const */
static uint8_t cx_remap_logged[CX_NREMAPS + 1][128];
static const struct cx_remap* cx_remap_for(JNIEnv* env, jobject data) {
  if (!cx_parcel_fid || !cx_parcel_data || !cx_parcel_size || !data) return 0;
  const void* p = (const void*)(intptr_t)J_GetLongField(env, data, cx_parcel_fid);
  if (!p) return 0;
  const uint8_t* b = cx_parcel_data(p);
  size_t sz = cx_parcel_size(p);
  if (!b || sz < 20) return 0;
  int32_t len = *(const int32_t*)(b + 12);
  if (len < 8 || len > 80 || 16 + (size_t)len * 2 > sz) return 0;
  const uint16_t* s = (const uint16_t*)(b + 16);
  for (int k = 0; k < CX_NREMAPS; k++) {
    const char* d = cx_remaps[k].desc;
    int i = 0;
    while (i < len && d[i] && s[i] == (uint8_t)d[i]) i++;
    if (i == len && !d[i]) return &cx_remaps[k];
  }
  return 0;
}

static uint8_t cx_transact(JNIEnv* env, jobject self, jint code, jobject data, jobject reply, jint flags) {
  const struct cx_remap* rm = (code >= 1 && code < 4096) ? cx_remap_for(env, data) : 0;
  if (rm && code <= rm->n) {
    int32_t a = rm->map[code];
    if (a == 0) {
      int k = (int)(rm - cx_remaps);
      if (code < 128 && !cx_remap_logged[k][code]) {
        cx_remap_logged[k][code] = 1;
        LOGW("binder: %s.%s exists only in OPPO's service; not sent, empty reply [%s]", rm->desc, rm->names[code],
             getprogname());
      }
      return 1;
    }
    code = a;
  }
  uint8_t r = cx_orig_transact(env, self, code, data, reply, flags);
  if (code > 1047 && cx_security_exception && J_ExceptionCheck(env)) {
    jobject t = J_ExceptionOccurred(env);
    if (t && J_IsInstanceOf(env, t, cx_security_exception)) {
      J_ExceptionClear(env);
      int seen = 0;
      for (int i = 0; i < cx_nrejected; i++) seen |= cx_rejected_codes[i] == code;
      if (!seen && cx_nrejected < 64) {
        cx_rejected_codes[cx_nrejected++] = code;
        LOGW("binder: transaction code %d was rejected by an AOSP service (no OPPO extension); empty reply [%s]",
             code, getprogname());
      }
      r = 1;
    }
    if (t) J_DeleteLocalRef(env, t);
  }
  return r;
}

/* ---- 画面の写し取り (ScreenCapture.nativeCaptureLayers) ----
 * ColorOS のぼかしサービス (com.oplus.blur) は、通知シェードなどの下の画面を、範囲を持たないレイヤーごと
 * 切り出し範囲を指定せずに写し取る。OPPO 版の SurfaceFlinger はそれで写せるが、AOSP 版は
 * 「Boundless layer, unspecified crop」で BAD_VALUE (-22) を返すので、ぼかす元の画像が取れず、
 * 通知シェードの背景が透明のまま (下の画面の文字と重なる)。切り出し範囲が空なら画面全体の大きさを入れてから渡す */
static jint (*a_capture_layers)(JNIEnv*, jclass, jobject, jlong, uint8_t);
static void *cx_fid_crop, *cx_fid_rl, *cx_fid_rt, *cx_fid_rr, *cx_fid_rb, *cx_mid_sysres, *cx_mid_metrics, *cx_fid_dw, *cx_fid_dh;
static jclass cx_res_cls;
static int cx_capture_ids(JNIEnv* e) {
  if (cx_fid_dh) return 1;
  jclass ca = J_FindClass(e, "android/window/ScreenCapture$CaptureArgs");
  jclass rc = J_FindClass(e, "android/graphics/Rect");
  jclass res = J_FindClass(e, "android/content/res/Resources");
  jclass dm = J_FindClass(e, "android/util/DisplayMetrics");
  if (!ca || !rc || !res || !dm) {
    J_ExceptionClear(e);
    return 0;
  }
  cx_fid_crop = J_GetFieldID(e, ca, "mSourceCrop", "Landroid/graphics/Rect;");
  cx_fid_rl = J_GetFieldID(e, rc, "left", "I");
  cx_fid_rt = J_GetFieldID(e, rc, "top", "I");
  cx_fid_rr = J_GetFieldID(e, rc, "right", "I");
  cx_mid_sysres = J_GetStaticMethodID(e, res, "getSystem", "()Landroid/content/res/Resources;");
  cx_mid_metrics = J_GetMethodID(e, res, "getDisplayMetrics", "()Landroid/util/DisplayMetrics;");
  cx_fid_dw = J_GetFieldID(e, dm, "widthPixels", "I");
  void* dh = J_GetFieldID(e, dm, "heightPixels", "I");
  cx_fid_rb = J_GetFieldID(e, rc, "bottom", "I");
  if (J_ExceptionCheck(e) || !cx_fid_crop || !cx_fid_rl || !cx_fid_rt || !cx_fid_rr || !cx_fid_rb || !cx_mid_sysres ||
      !cx_mid_metrics || !cx_fid_dw || !dh) {
    J_ExceptionClear(e);
    return 0;
  }
  cx_res_cls = (jclass)J_NewGlobalRef(e, res);
  cx_fid_dh = dh;
  return 1;
}
static void cx_fill_capture_crop(JNIEnv* e, jobject args) {
  if (!cx_capture_ids(e)) return;
  jobject r = J_GetObjectField(e, args, cx_fid_crop);
  if (!r) return;
  if (J_GetIntField(e, r, cx_fid_rr) > J_GetIntField(e, r, cx_fid_rl) &&
      J_GetIntField(e, r, cx_fid_rb) > J_GetIntField(e, r, cx_fid_rt)) {
    J_DeleteLocalRef(e, r);
    return; /* 範囲が指定されている */
  }
  jobject res = J_CallStaticObjectMethod0(e, cx_res_cls, cx_mid_sysres);
  jobject dm = res ? J_CallObjectMethodA(e, res, cx_mid_metrics, 0) : 0;
  if (J_ExceptionCheck(e)) J_ExceptionClear(e);
  if (dm) {
    jint w = J_GetIntField(e, dm, cx_fid_dw), h = J_GetIntField(e, dm, cx_fid_dh);
    if (w > 0 && h > 0) {
      J_SetIntField(e, r, cx_fid_rl, 0);
      J_SetIntField(e, r, cx_fid_rt, 0);
      J_SetIntField(e, r, cx_fid_rr, w);
      J_SetIntField(e, r, cx_fid_rb, h);
    }
    J_DeleteLocalRef(e, dm);
  }
  if (res) J_DeleteLocalRef(e, res);
  J_DeleteLocalRef(e, r);
}
static jint cx_capture_layers(JNIEnv* e, jclass c, jobject args, jlong listener, uint8_t sync) {
  if (args) cx_fill_capture_crop(e, args);
  return a_capture_layers ? a_capture_layers(e, c, args, listener, sync) : -22;
}

/* 登録のときに AOSP の native を自前の関数で包むもの (元の関数は orig に覚える) */
struct cx_wrap {
  const char *name, *sig;
  void** orig;
  void* fn;
};
static const struct cx_wrap cx_wraps[] = {
    {"nativeCaptureLayers", "(Landroid/window/ScreenCapture$LayerCaptureArgs;JZ)I", (void**)&a_capture_layers,
     (void*)&cx_capture_layers},
};

/* 登録先のクラス c が name のクラスか */
static int cx_class_is(JNIEnv* env, jclass c, const char* name) {
  jclass k = J_FindClass(env, name);
  if (!k) {
    J_ExceptionClear(env);
    return 0;
  }
  int same = J_IsSameObject(env, c, k) != 0;
  J_DeleteLocalRef(env, k);
  return same;
}

/* OPPO の OplusRenderNodeAnimator にある RenderNode のプロパティ設定 (nSetAlpha など、どれも @CriticalNative) は
 * AOSP の RenderNode の同じ名前・同じ型の native と同じ処理なので、AOSP の関数をそのまま登録する
 * (空実装のままだと、OPPO のコードが描画スレッド側で直接変える透明度や位置が反映されない) */
static const char* const cx_rn_alias[] = {
    "nSetAlpha", "nSetElevation", "nSetTranslationX", "nSetTranslationY", "nSetTranslationZ", "nSetRotation",
    "nSetRotationX", "nSetRotationY", "nSetScaleX", "nSetScaleY", "nSetPivotX", "nSetPivotY", "nResetPivot",
    "nSetLeft", "nSetTop", "nSetRight", "nSetBottom", "nSetLeftTopRightBottom", "nOffsetLeftAndRight",
    "nOffsetTopAndBottom", "nSetClipBounds", "nSetClipBoundsEmpty", "nSetClipToBounds", "nSetClipToOutline",
    "nSetOutlineEmpty", "nSetOutlineNone", "nSetOutlineRoundRect", "nSetRevealClip", "nSetSpotShadowColor",
    "nSetRenderEffect",
};
static void cx_alias_rendernode(JNIEnv* env, const JNINativeMethod* m, jint n) {
  jclass k = J_FindClass(env, "android/view/OplusRenderNodeAnimator");
  if (!k) {
    J_ExceptionClear(env);
    return;
  }
  int done = 0;
  for (jint i = 0; i < n; i++) {
    int listed = 0;
    for (size_t a = 0; a < sizeof(cx_rn_alias) / sizeof(cx_rn_alias[0]) && !listed; a++)
      listed = !strcmp(m[i].name, cx_rn_alias[a]);
    if (!listed) continue;
    int found = 0; /* OPPO のクラスに同じ名前・型の native があるか */
    for (int j = 0; j < CX_NMETHODS && !found; j++)
      found = !strcmp(cx_natives[j].name, m[i].name) && !strcmp(cx_natives[j].sig, m[i].signature) &&
              !strcmp(cx_classes[cx_natives[j].cls], "android/view/OplusRenderNodeAnimator");
    if (!found) continue;
    if (cx_register(env, k, &m[i], 1) == 0)
      done++;
    else
      J_ExceptionClear(env);
  }
  J_DeleteLocalRef(env, k);
  if (done) LOGI("OplusRenderNodeAnimator: %d RenderNode property setters bound to AOSP [%s]", done, getprogname());
}

static jint cx_RegisterNatives(JNIEnv* env, jclass c, const JNINativeMethod* m, jint n) {
  cx_sweep_if_new_loader(env, c);
  /* system_server で最初の登録 (libandroid_servers の JNI_OnLoad、起動のごく早い段階) で補助を入れる */
  if (!cx_helper_loaded && !strcmp(getprogname(), "system_server")) cx_load_helper(env);
  allow_fn_t allow = 0;
  JNINativeMethod local[64];
  const JNINativeMethod* use = m;
  int is_render_node = -1; /* まだ調べていない */
  for (jint i = 0; i < n; i++) {
    for (size_t k = 0; k < sizeof(cx_caps) / sizeof(cx_caps[0]); k++)
      if (!*cx_caps[k].slot && !strcmp(m[i].name, cx_caps[k].name) && !strcmp(m[i].signature, cx_caps[k].sig) &&
          (!cx_caps[k].cls || cx_class_is(env, c, cx_caps[k].cls)))
        *cx_caps[k].slot = m[i].fnPtr;
    if (is_render_node < 0 && !strcmp(m[i].name, "nSetAlpha") && !strcmp(m[i].signature, "(JF)Z"))
      is_render_node = cx_class_is(env, c, "android/graphics/RenderNode");
    for (size_t w = 0; w < sizeof(cx_wraps) / sizeof(cx_wraps[0]); w++) {
      if (*cx_wraps[w].orig || n > 64 || strcmp(m[i].name, cx_wraps[w].name) || strcmp(m[i].signature, cx_wraps[w].sig))
        continue;
      if (use == m) {
        for (jint k = 0; k < n; k++) local[k] = m[k];
        use = local;
      }
      *cx_wraps[w].orig = m[i].fnPtr;
      local[i].fnPtr = cx_wraps[w].fn;
    }
    if (!strcmp(m[i].name, "nativeAllowFileAcrossFork") && !strcmp(m[i].signature, "(Ljava/lang/String;)V"))
      allow = (allow_fn_t)m[i].fnPtr;
    else if (!strcmp(m[i].name, "transactNative") && !strcmp(m[i].signature, "(ILandroid/os/Parcel;Landroid/os/Parcel;I)Z") &&
             n <= 64 && !cx_orig_transact) {
      jclass se = J_FindClass(env, "java/lang/SecurityException");
      if (se) {
        cx_security_exception = (jclass)J_NewGlobalRef(env, se);
        J_DeleteLocalRef(env, se);
        jclass pc = J_FindClass(env, "android/os/Parcel");
        if (pc) {
          cx_parcel_fid = J_GetFieldID(env, pc, "mNativePtr", "J");
          if (!cx_parcel_fid) J_ExceptionClear(env);
          J_DeleteLocalRef(env, pc);
        } else {
          J_ExceptionClear(env);
        }
        void* lb = dlopen("libbinder.so", RTLD_NOW | RTLD_NOLOAD);
        if (lb) {
          cx_parcel_data = (const uint8_t* (*)(const void*))dlsym(lb, "_ZNK7android6Parcel4dataEv");
          cx_parcel_size = (size_t (*)(const void*))dlsym(lb, "_ZNK7android6Parcel8dataSizeEv");
        }
        LOGI("binder wrapper installed (AIDL remap %s) [%s]", cx_parcel_fid && cx_parcel_data && cx_parcel_size ? "on" : "OFF",
             getprogname());
        if (use == m) {
          for (jint k = 0; k < n; k++) local[k] = m[k];
          use = local;
        }
        cx_orig_transact = (transact_fn_t)m[i].fnPtr;
        local[i].fnPtr = (void*)&cx_transact;
      } else {
        J_ExceptionClear(env);
      }
    }
  }
  m = use;
  if (cx_orig_RegisterNatives(env, c, m, n) != 0) {
    J_ExceptionClear(env);
    for (jint i = 0; i < n; i++) {
      if (cx_orig_RegisterNatives(env, c, &m[i], 1) != 0) {
        J_ExceptionClear(env);
        LOGW("RegisterNatives: %s%s does not exist in ColorOS's class, skipped [%s]", m[i].name, m[i].signature,
             getprogname());
      }
    }
  }
  if (allow && !cx_allow_count) cx_allow_my_partitions(env, allow);
  if (is_render_node == 1) cx_alias_rendernode(env, m, n);
  return 0;
}

/* libart.so の動的シンボルを名前で引く (libart は APEX の名前空間にあり dlopen できないため、
 * dl_iterate_phdr で読み込み済みのイメージを見て GNU hash 表を引く) */
struct cx_symq {
  const char* lib;
  const char* sym;
  void* addr;
};
static uint32_t cx_gnu_hash(const char* s) {
  uint32_t h = 5381;
  for (; *s; s++) h = (h << 5) + h + (uint8_t)*s;
  return h;
}
static int cx_phdr_cb(struct dl_phdr_info* info, size_t size, void* data) {
  (void)size;
  struct cx_symq* q = (struct cx_symq*)data;
  const char* n = info->dlpi_name;
  if (!n) return 0;
  size_t len = 0, ll = 0;
  while (n[len]) len++;
  while (q->lib[ll]) ll++;
  if (len < ll || strcmp(n + len - ll, q->lib) != 0) return 0;
  const Elf64_Dyn* dyn = 0;
  for (int i = 0; i < info->dlpi_phnum; i++)
    if (info->dlpi_phdr[i].p_type == 2 /* PT_DYNAMIC */) dyn = (const Elf64_Dyn*)(info->dlpi_addr + info->dlpi_phdr[i].p_vaddr);
  if (!dyn) return 0;
  const char* strtab = 0;
  const Elf64_Sym* symtab = 0;
  const uint32_t* gnu = 0;
  for (; dyn->d_tag; dyn++) {
    uint64_t p = dyn->d_val < info->dlpi_addr ? info->dlpi_addr + dyn->d_val : dyn->d_val;
    if (dyn->d_tag == 5) strtab = (const char*)p;
    else if (dyn->d_tag == 6) symtab = (const Elf64_Sym*)p;
    else if (dyn->d_tag == 0x6ffffef5) gnu = (const uint32_t*)p;
  }
  if (!strtab || !symtab || !gnu) return 0;
  uint32_t h = cx_gnu_hash(q->sym), nb = gnu[0], symoff = gnu[1], bloom = gnu[2];
  const uint32_t* buckets = gnu + 4 + bloom * 2; /* 64 ビットのブルームフィルタ語 */
  const uint32_t* chain = buckets + nb;
  uint32_t i = buckets[h % nb];
  if (i < symoff) return 1;
  for (;; i++) {
    uint32_t ch = chain[i - symoff];
    if ((h | 1) == (ch | 1) && !strcmp(strtab + symtab[i].st_name, q->sym) && symtab[i].st_shndx) {
      q->addr = (void*)(info->dlpi_addr + symtab[i].st_value);
      return 1;
    }
    if (ch & 1) return 1;
  }
}

static void* cx_jni_table[JNI_TABLE_SIZE];
static int cx_installed;

/* JNI 関数表を、RegisterNatives だけ差し替えたものに替える (全スレッド、以後 fork する子にも効く) */
static void cx_install(void) {
  if (cx_installed) return;
  cx_installed = 1;
  void* nh = dlopen("libnativehelper.so", RTLD_NOW | RTLD_NOLOAD);
  jint (*getvms)(JavaVM**, jsize, jsize*) = nh ? (jint (*)(JavaVM**, jsize, jsize*))dlsym(nh, "JNI_GetCreatedJavaVMs") : 0;
  JavaVM* vm = 0;
  jsize nvm = 0;
  JNIEnv* env = 0;
  if (!getvms || getvms(&vm, 1, &nvm) != JNI_OK || nvm < 1 || J_GetEnv(vm, (void**)&env, JNI_VERSION_1_6) != JNI_OK) {
    LOGW("install: no JavaVM yet [%s]", getprogname());
    return;
  }
  void* const* orig = *env;
  for (int i = 0; i < JNI_TABLE_SIZE; i++) cx_jni_table[i] = orig[i];
  cx_orig_RegisterNatives = (RegisterNatives_t)orig[215];
  cx_jni_table[215] = (void*)&cx_RegisterNatives;
  struct cx_symq q = {"/libart.so", "_ZN3art9JNIEnvExt16SetTableOverrideEPK18JNINativeInterface", 0};
  dl_iterate_phdr(cx_phdr_cb, &q);
  if (q.addr) {
    ((void (*)(const void*))q.addr)(cx_jni_table);
    LOGI("JNI table override installed (tolerant RegisterNatives) [%s pid %d]", getprogname(), getpid());
  } else {
    *(void**)env = cx_jni_table; /* 代わりに今のスレッドの JNIEnv だけ差し替える */
    LOGW("SetTableOverride not found; replaced the main thread's JNI table only [%s]", getprogname());
  }
  cx_sweep(env, "boot classpath", 0);
}

/* このプロセスで、別の実体 (zygote が LD_PRELOAD した libcolorosx86.so) が JNI 表を差し替え済みか。
 * 差し替え済みなら RegisterNatives の位置 (215 番) はその実体の cx_RegisterNatives を指している */
static int cx_other_copy_installed(JNIEnv* env) {
  if (cx_installed) return 0;
  void* rn = ((void* const*)*env)[215];
  if (rn == (void*)&cx_RegisterNatives) return 0;
  Dl_info info = {0, 0, 0, 0};
  if (!dladdr(rn, &info) || !info.dli_fname) {
    LOGW("copy check: RegisterNatives slot %p is not in a loaded library [%s]", rn, getprogname());
    return 0;
  }
  static const char want[] = "/libcolorosx86.so";
  size_t n = 0, w = sizeof(want) - 1;
  while (info.dli_fname[n]) n++;
  int yes = n >= w && !strcmp(info.dli_fname + n - w, want);
  if (!yes) LOGW("copy check: RegisterNatives slot is in %s [%s]", info.dli_fname, getprogname());
  return yes;
}

/* libandroid_runtime の AndroidRuntime::startReg は、native の登録を始める直前にこれを呼ぶ */
typedef int (*android_create_thread_fn)(void*, void*, const char*, int32_t, size_t, void**);
EXPORT void androidSetCreateThreadFunc(android_create_thread_fn func) {
  static void (*real)(android_create_thread_fn);
  if (!real) {
    real = (void (*)(android_create_thread_fn))dlsym(RTLD_NEXT, "androidSetCreateThreadFunc");
    if (!real) {
      void* u = dlopen("libutils.so", RTLD_NOW | RTLD_NOLOAD);
      if (u) real = (void (*)(android_create_thread_fn))dlsym(u, "androidSetCreateThreadFunc");
    }
  }
  cx_install();
  if (real) real(func);
}

/* libnativehelper の (inline でない) jniRegisterNativeMethods を使う古いライブラリ向け */
EXPORT int jniRegisterNativeMethods(JNIEnv* env, const char* className, const JNINativeMethod* methods, int n) {
  jclass c = J_FindClass(env, className);
  if (!c) {
    J_ExceptionClear(env);
    LOGW("register: class %s not found, %d native methods skipped", className, n);
    return 0;
  }
  if (cx_register(env, c, methods, n) != 0) {
    J_ExceptionClear(env);
    for (int i = 0; i < n; i++) {
      if (cx_register(env, c, &methods[i], 1) != 0) {
        J_ExceptionClear(env);
        LOGW("register: %s.%s%s does not exist in ColorOS's class, skipped", className, methods[i].name,
             methods[i].signature);
      }
    }
  }
  J_DeleteLocalRef(env, c);
  return 0;
}

/* ---- 2. OPPO 独自ライブラリの名前で読み込まれたとき ---- */
EXPORT jint JNI_OnLoad(JavaVM* vm, void* reserved) {
  (void)reserved;
  JNIEnv* env = 0;
  if (J_GetEnv(vm, (void**)&env, JNI_VERSION_1_6) == JNI_OK && env) {
    Dl_info info = {0, 0, 0, 0};
    /* &JNI_OnLoad は先に読み込まれた本体の関数に解決されることがあるので、隠しシンボルで自分のファイル名を引く */
    dladdr((const void*)&cx_sweep, &info);
    cx_sweep(env, info.dli_fname ? info.dli_fname : "JNI_OnLoad", cx_other_copy_installed(env));
  }
  return JNI_VERSION_1_6;
}

/* ---- 4. ネイティブブリッジ (ro.dalvik.vm.native.bridge=libcolorosx86.so) ----
 * アプリの arm64 用 JNI ライブラリの読み込み口。/system/lib64/libndk_translation.so (Google 公式の ARM 翻訳層。
 * Android エミュレーターの x86_64 システムイメージから取り出したもの) があれば、それに中継して本当に翻訳実行する。
 * 翻訳層が無いとき、または読み込みに失敗したとき (OPPO 独自のシステムライブラリに依存している など) は、
 * これまでどおり「読み込んだことにする」(要求されたシンボルはすべて 0 を返す関数) に切り替える。
 * 構造体の並びは x86_64 の libnativebridge.so (Android 16) の逆アセンブルで確認済み:
 * getTrampoline 0x18, isSupported 0x20, isCompatibleWith 0x30, isPathSupported 0x50,
 * createNamespace 0x60, linkNamespaces 0x68, loadLibraryExt 0x70, getExportedNamespace 0x80,
 * getTrampolineWithJNICallType 0x90, getTrampolineForFunctionPointer 0x98, isNativeBridgeFunctionPointer 0xa0 */
struct NativeBridgeCallbacks {
  uint32_t version;
  _Bool (*initialize)(const void*, const char*, const char*);
  void* (*loadLibrary)(const char*, int);
  void* (*getTrampoline)(void*, const char*, const char*, uint32_t);
  _Bool (*isSupported)(const char*);
  const void* (*getAppEnv)(const char*);
  _Bool (*isCompatibleWith)(uint32_t);
  void* (*getSignalHandler)(int);
  int (*unloadLibrary)(void*);
  const char* (*getError)(void);
  _Bool (*isPathSupported)(const char*);
  _Bool (*initAnonymousNamespace)(const char*, const char*);
  void* (*createNamespace)(const char*, const char*, const char*, uint64_t, const char*, void*);
  _Bool (*linkNamespaces)(void*, void*, const char*);
  void* (*loadLibraryExt)(const char*, int, void*);
  void* (*getVendorNamespace)(void);
  void* (*getExportedNamespace)(const char*);
  void (*preZygoteFork)(void);
  void* (*getTrampolineWithJNICallType)(void*, const char*, const char*, uint32_t, int);
  const void* (*getTrampolineForFunctionPointer)(const void*, const char*, uint32_t, int);
  _Bool (*isNativeBridgeFunctionPointer)(const void*);
};
_Static_assert(offsetof(struct NativeBridgeCallbacks, getTrampoline) == 0x18, "layout");
_Static_assert(offsetof(struct NativeBridgeCallbacks, isPathSupported) == 0x50, "layout");
_Static_assert(offsetof(struct NativeBridgeCallbacks, createNamespace) == 0x60, "layout");
_Static_assert(offsetof(struct NativeBridgeCallbacks, loadLibraryExt) == 0x70, "layout");
_Static_assert(offsetof(struct NativeBridgeCallbacks, getExportedNamespace) == 0x80, "layout");
_Static_assert(offsetof(struct NativeBridgeCallbacks, getTrampolineWithJNICallType) == 0x90, "layout");
_Static_assert(offsetof(struct NativeBridgeCallbacks, isNativeBridgeFunctionPointer) == 0xa0, "layout");

struct cx_nb_ns {
  int unused;
};
static struct cx_nb_ns cx_ns; /* 自前 (翻訳しない) の名前空間 */
static int cx_fake_handle;    /* 自前 (翻訳しない) のライブラリ */
static const struct NativeBridgeCallbacks* cx_rnb; /* 本物の翻訳層 (無ければ 0) */
static int cx_rnb_tried, cx_rnb_ok, cx_last_real;
/* 本物の翻訳層の version が n 以上で、その欄が埋まっているときだけ呼ぶ */
#define RNB(n, f) (cx_rnb && cx_rnb_ok && cx_rnb->version >= (n) && cx_rnb->f)

/* zygote で 1 回だけ読み込む (fork した子に引き継がれる) */
static void cx_rnb_load(void) {
  if (cx_rnb_tried) return;
  cx_rnb_tried = 1;
  void* h = dlopen("libndk_translation.so", RTLD_NOW);
  if (!h) {
    LOGI("native bridge: libndk_translation.so not found; arm64 libraries will not be translated [%s]", getprogname());
    return;
  }
  cx_rnb = (const struct NativeBridgeCallbacks*)dlsym(h, "NativeBridgeItf");
  if (!cx_rnb) {
    LOGW("native bridge: libndk_translation.so has no NativeBridgeItf [%s]", getprogname());
    return;
  }
  cx_rnb_ok = 1;
  LOGI("native bridge: libndk_translation.so loaded (version %u) [%s pid %d]", cx_rnb->version, getprogname(), getpid());
}

static jint cx_nb_jni_onload(JavaVM* vm, void* reserved) {
  (void)vm;
  (void)reserved;
  return JNI_VERSION_1_6;
}

static _Bool nb_initialize(const void* runtime_cbs, const char* private_dir, const char* isa) {
  cx_rnb_load();
  if (RNB(1, initialize)) {
    if (cx_rnb->initialize(runtime_cbs, private_dir, isa)) {
      LOGI("native bridge: translating %s with libndk_translation [%s pid %d]", isa ? isa : "?", getprogname(), getpid());
      return 1;
    }
    LOGW("native bridge: libndk_translation initialize failed; no translation [%s]", getprogname());
    cx_rnb_ok = 0;
  }
  LOGI("native bridge (no translation) for %s [%s pid %d]", isa ? isa : "?", getprogname(), getpid());
  return 1;
}
static void* cx_fake_load(const char* path) {
  LOGI("native bridge: %s is not translated; all of its functions return 0 [%s]", path ? path : "?", getprogname());
  cx_last_real = 0;
  return &cx_fake_handle;
}
static char cx_lower(char ch) { return ch >= 'A' && ch <= 'Z' ? (char)(ch - 'A' + 'a') : ch; }
static int cx_icontains(const char* s, const char* sub) {
  for (; *s; s++) {
    size_t k = 0;
    while (sub[k] && s[k] && cx_lower(s[k]) == sub[k]) k++;
    if (!sub[k]) return 1;
  }
  return 0;
}
/* 翻訳に失敗したとき、空実装で「読み込んだことにする」か、普通に失敗を返すか。
 * 要求されたライブラリそのものが無く (dlopen failed: library "<それ>" not found)、名前も OPPO 系でないもの
 * (Google のアプリが任意で探す libcurve25519.so や分割 APK のライブラリ など) は、実機でも無いのが普通で、
 * アプリは無いときの代わりの処理を持っている。空実装にすると暗号などの関数が 0 を返して誤動作するので、失敗を返す。
 * OPPO のシステムライブラリ (実機の ColorOS にはある) や、依存先が足りないだけのものは空実装にする */
static int cx_should_fake(const char* path, const char* err) {
  if (!path || !err) return 1;
  const char* base = path;
  for (const char* p = path; *p; p++)
    if (*p == '/') base = p + 1;
  const char* q = err;
  for (; *q; q++)
    if (!strncmp(q, "library \"", 9)) break;
  if (!*q) return 1; /* 見つからない以外の失敗 (形式・依存の解決など) */
  q += 9;
  size_t n = 0;
  while (q[n] && q[n] != '"') n++;
  if (strncmp(q + n, "\" not found", 11) || strncmp(q, base, n) || base[n]) return 1; /* 足りないのは依存先 */
  static const char* const oppo[] = {"oplus", "oppo", "coloros", "heytap", "nearme", "oneplus", "realme"};
  for (size_t i = 0; i < sizeof(oppo) / sizeof(oppo[0]); i++)
    if (cx_icontains(base, oppo[i])) return 1;
  return 0;
}
static void* nb_loadLibrary(const char* path, int flag) {
  if (RNB(1, loadLibrary)) {
    void* h = cx_rnb->loadLibrary(path, flag);
    if (h) {
      cx_last_real = 1;
      return h;
    }
    const char* err = RNB(3, getError) ? cx_rnb->getError() : 0;
    if (!cx_should_fake(path, err)) {
      cx_last_real = 1; /* getError は翻訳層のエラーを返す */
      return 0;
    }
    LOGW("native bridge: translation of %s failed (%s); falling back to stubs [%s]", path ? path : "?", err ? err : "?",
         getprogname());
  }
  return cx_fake_load(path);
}
static void* cx_fake_trampoline(const char* name, const char* shorty) {
  if (!name) return 0;
  if (!strcmp(name, "JNI_OnLoad")) return (void*)&cx_nb_jni_onload;
  LOGI("native bridge: %s (%s) -> stub [%s]", name, shorty ? shorty : "-", getprogname());
  return (void*)cx_zero;
}
static void* nb_getTrampoline(void* handle, const char* name, const char* shorty, uint32_t len) {
  if (handle != &cx_fake_handle && RNB(1, getTrampoline)) return cx_rnb->getTrampoline(handle, name, shorty, len);
  return cx_fake_trampoline(name, shorty);
}
static _Bool nb_isSupported(const char* path) {
  (void)path;
  return 1; /* 翻訳できなくても自前で受ける */
}
static const void* nb_getAppEnv(const char* isa) {
  if (RNB(1, getAppEnv)) return cx_rnb->getAppEnv(isa);
  return 0; /* os.arch などは x86_64 のままにする */
}
static _Bool nb_isCompatibleWith(uint32_t v) {
  cx_rnb_load(); /* libnativebridge は zygote で読み込んだ直後にこれを呼ぶ */
  if (cx_rnb && cx_rnb_ok && cx_rnb->version >= 2 && cx_rnb->isCompatibleWith && !cx_rnb->isCompatibleWith(v)) {
    LOGW("native bridge: libndk_translation is not compatible with runtime version %u; no translation [%s]", v,
         getprogname());
    cx_rnb_ok = 0;
  }
  return v <= 8;
}
static void* nb_getSignalHandler(int sig) {
  if (RNB(2, getSignalHandler)) return cx_rnb->getSignalHandler(sig);
  return 0;
}
static int nb_unloadLibrary(void* h) {
  if (h != &cx_fake_handle && RNB(3, unloadLibrary)) return cx_rnb->unloadLibrary(h);
  return 0;
}
static const char* nb_getError(void) {
  if (cx_last_real && RNB(3, getError)) return cx_rnb->getError();
  return "colorosx86 stub native bridge";
}
/* クラスローダーの名前空間を「翻訳する側」にするかの判定。本物の翻訳層があればその答え (arm を含むパスだけ 1) に従う。
 * 常に 1 にしていた間は、arm64 のアプリのプロセスの中で x86_64 のライブラリを持つクラスローダー (WebView・Google Play
 * 開発者サービスのモジュールなど) まで翻訳する側になり、x86_64 の WebView の libwebviewchromium_plat_support を arm64 版で
 * 読んで JNI_OnLoad が「Bad trampoline」で落ちていた (Google アプリ・マップなど。2026-11-29) */
static _Bool nb_isPathSupported(const char* p) {
  if (RNB(3, isPathSupported)) return cx_rnb->isPathSupported(p);
  return 1;
}
static _Bool nb_initAnonymousNamespace(const char* a, const char* b) {
  if (RNB(3, initAnonymousNamespace) && !cx_rnb->initAnonymousNamespace(a, b))
    LOGW("native bridge: libndk_translation initAnonymousNamespace failed [%s]", getprogname());
  return 1;
}
static void* nb_createNamespace(const char* name, const char* ld_path, const char* default_path, uint64_t type,
                                const char* permitted, void* parent) {
  if (RNB(3, createNamespace) && (parent == 0 || parent != (void*)&cx_ns)) {
    void* ns = cx_rnb->createNamespace(name, ld_path, default_path, type, permitted, parent);
    if (ns) return ns;
    LOGW("native bridge: libndk_translation createNamespace(%s) failed (%s) [%s]", name ? name : "?",
         RNB(3, getError) ? cx_rnb->getError() : "?", getprogname());
  }
  return &cx_ns;
}
static _Bool nb_linkNamespaces(void* from, void* to, const char* libs) {
  if (from != (void*)&cx_ns && to != (void*)&cx_ns && RNB(3, linkNamespaces)) return cx_rnb->linkNamespaces(from, to, libs);
  return 1;
}
static void* nb_loadLibraryExt(const char* path, int flag, void* ns) {
  if (ns != (void*)&cx_ns && RNB(3, loadLibraryExt)) {
    void* h = cx_rnb->loadLibraryExt(path, flag, ns);
    if (h) {
      cx_last_real = 1;
      return h;
    }
    const char* err = RNB(3, getError) ? cx_rnb->getError() : 0;
    if (!cx_should_fake(path, err)) {
      cx_last_real = 1; /* getError は翻訳層のエラーを返す */
      return 0;
    }
    LOGW("native bridge: translation of %s failed (%s); falling back to stubs [%s]", path ? path : "?", err ? err : "?",
         getprogname());
  }
  return cx_fake_load(path);
}
static void* nb_getVendorNamespace(void) {
  if (RNB(4, getVendorNamespace)) {
    void* ns = cx_rnb->getVendorNamespace();
    if (ns) return ns;
  }
  return &cx_ns;
}
static void* nb_getExportedNamespace(const char* name) {
  if (RNB(5, getExportedNamespace)) {
    void* ns = cx_rnb->getExportedNamespace(name);
    if (ns) return ns;
  }
  return &cx_ns;
}
static void nb_preZygoteFork(void) {
  if (RNB(6, preZygoteFork)) cx_rnb->preZygoteFork();
}
static void* nb_getTrampolineWithJNICallType(void* h, const char* name, const char* shorty, uint32_t len, int type) {
  if (h != &cx_fake_handle) {
    if (RNB(7, getTrampolineWithJNICallType)) return cx_rnb->getTrampolineWithJNICallType(h, name, shorty, len, type);
    if (RNB(1, getTrampoline)) return cx_rnb->getTrampoline(h, name, shorty, len);
  }
  return cx_fake_trampoline(name, shorty);
}
static const void* nb_getTrampolineForFunctionPointer(const void* method, const char* shorty, uint32_t len, int type) {
  /* 翻訳されたコードが RegisterNatives で渡した arm64 の関数なら翻訳層の入口に、x86_64 の関数ならそのまま */
  if (RNB(7, getTrampolineForFunctionPointer) &&
      (!RNB(8, isNativeBridgeFunctionPointer) || cx_rnb->isNativeBridgeFunctionPointer(method)))
    return cx_rnb->getTrampolineForFunctionPointer(method, shorty, len, type);
  return method;
}
static _Bool nb_isNativeBridgeFunctionPointer(const void* method) {
  if (RNB(8, isNativeBridgeFunctionPointer)) return cx_rnb->isNativeBridgeFunctionPointer(method);
  return 0;
}
#undef RNB


EXPORT const struct NativeBridgeCallbacks NativeBridgeItf = {
    8,
    nb_initialize,
    nb_loadLibrary,
    nb_getTrampoline,
    nb_isSupported,
    nb_getAppEnv,
    nb_isCompatibleWith,
    nb_getSignalHandler,
    nb_unloadLibrary,
    nb_getError,
    nb_isPathSupported,
    nb_initAnonymousNamespace,
    nb_createNamespace,
    nb_linkNamespaces,
    nb_loadLibraryExt,
    nb_getVendorNamespace,
    nb_getExportedNamespace,
    nb_preZygoteFork,
    nb_getTrampolineWithJNICallType,
    nb_getTrampolineForFunctionPointer,
    nb_isNativeBridgeFunctionPointer,
};

EXPORT const char colorosx86_version[] = "colorosx86 1";
