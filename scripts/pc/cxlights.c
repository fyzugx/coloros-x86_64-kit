/*
 * cxlights: PC 用のライトの HAL (android.hardware.light.ILights/default)。画面の明るさ (バックライト) を、
 * カーネルの /sys/class/backlight に伝える (ColorOS x86 PC。2026-11-28)。
 *
 * 仮想端末のライトの HAL (com.google.cf.light) はホストに状態を送るもので、PC では相手がいないので外してある。
 * ライトの HAL が無いと、Android の画面の明るさ (明るさのつまみ・自動調整・画面が暗くなる動き) は何もしない。
 * 画面の合成の部品 (drm_hwcomposer) は明るさに対応していないので、Android は最初の画面の明るさをライトの HAL の
 * BACKLIGHT で変える (LocalDisplayAdapter の BacklightAdapter)。そこで BACKLIGHT を 1 つだけ持つ HAL を作る:
 *   - getLights()            : { id 0, ordinal 0, BACKLIGHT } を返す
 *   - setLightState(0, 状態)  : 色の下位 8 ビット (0〜255) を、バックライトの max_brightness に合わせて brightness に書く
 *                                (0 より大きいときは最低 1。一般の Linux と同じく firmware > platform > raw の順に選ぶ)
 * ノートパソコン以外 (バックライトの無い PC) では何もしない。
 *
 * ColorOS は明るさを AOSP の道 (BacklightAdapter → ライトの HAL) では出さず (backlight=-1.0 のまま)、OPPO の画面の HAL
 * (vendor.oplus.hardware.displaypanelfeature。PC には無い) に出す。そのため、ColorOS が実際に使っている明るさ
 * (debug.tracing.screen_brightness。ColorOS の単位で 222〜8191、最大は sys.oplus.multibrightness) と画面の状態
 * (debug.tracing.screen_state。1 = 消灯) を見張り、同じようにバックライトに書く (消灯中は 0)。AOSP の道で来たときも書く
 *
 * 生成されたコード (AIDL の NDK の部品) は使わず、libbinder_ndk の C の関数で直接書く (Android の AIDL の決まりどおりの並び:
 * 安定した parcelable は「null でない印 (1)」と「大きさ」を前に置く)。Android NDK でビルドし、system の libbinder_ndk.so と
 * つなぐ (81_build_pc_images.sh)。/odm/etc/vintf/manifest/cxlights.xml で宣言する
 */
#include <android/binder_ibinder.h>
#include <android/binder_parcel.h>
#include <android/binder_status.h>
#include <android/log.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/system_properties.h>
#include <time.h>
#include <unistd.h>

/* NDK の公開ヘッダーに無い (LLNDK の) 関数 */
binder_exception_t AServiceManager_addService(AIBinder *binder, const char *instance);
void ABinderProcess_setThreadPoolMaxThreadCount(uint32_t numThreads);
void ABinderProcess_joinThreadPool(void);
void AIBinder_markVintfStability(AIBinder *binder);

#define TAG "cxlights"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, TAG, __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, TAG, __VA_ARGS__)

#define DESCRIPTOR "android.hardware.light.ILights"
#define INSTANCE DESCRIPTOR "/default"
enum {
    TX_SET_LIGHT_STATE = FIRST_CALL_TRANSACTION + 0,
    TX_GET_LIGHTS = FIRST_CALL_TRANSACTION + 1,
    TX_GET_INTERFACE_HASH = 16777213,
    TX_GET_INTERFACE_VERSION = 16777214,
};
#define LIGHT_TYPE_BACKLIGHT 0
#define INTERFACE_VERSION 2

static char g_dir[300];  /* 選んだバックライト (/sys/class/backlight/<名前>) */
static long g_max;

static long read_long(const char *dir, const char *name) {
    char p[400], buf[64];
    snprintf(p, sizeof p, "%s/%s", dir, name);
    int fd = open(p, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, sizeof buf - 1);
    close(fd);
    if (n <= 0) return -1;
    buf[n] = 0;
    return strtol(buf, NULL, 10);
}

static int read_str(const char *dir, const char *name, char *out, size_t len) {
    char p[400];
    snprintf(p, sizeof p, "%s/%s", dir, name);
    int fd = open(p, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, out, len - 1);
    close(fd);
    if (n <= 0) return -1;
    out[n] = 0;
    char *nl = strchr(out, '\n');
    if (nl) *nl = 0;
    return 0;
}

/* バックライトを選ぶ (GPU のドライバーは後から読み込まれるので、見つかるまで毎回探す) */
static int pick_backlight(void) {
    if (g_dir[0]) return 0;
    static const char *order[] = {"firmware", "platform", "raw"};
    for (int pass = 0; pass < 3; pass++) {
        DIR *d = opendir("/sys/class/backlight");
        if (!d) return -1;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (e->d_name[0] == '.') continue;
            char dir[300], type[32];
            snprintf(dir, sizeof dir, "/sys/class/backlight/%s", e->d_name);
            if (read_str(dir, "type", type, sizeof type) < 0 || strcmp(type, order[pass])) continue;
            long max = read_long(dir, "max_brightness");
            if (max <= 0) continue;
            snprintf(g_dir, sizeof g_dir, "%s", dir);
            g_max = max;
            closedir(d);
            LOGI("backlight: %s (%s, max %ld)", g_dir, type, g_max);
            return 0;
        }
        closedir(d);
    }
    return -1;
}

/* 明るさ (0.0〜1.0) をバックライトに書く。ライトの HAL の呼び出しと、明るさの見張り (別のスレッド) の両方から呼ぶ */
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static void set_backlight_frac(double frac) {
    static long last = -1;
    static int said_none;
    pthread_mutex_lock(&g_lock);
    if (pick_backlight() < 0) {
        if (!said_none++) LOGI("brightness %.3f: no backlight (/sys/class/backlight is empty)", frac);
        pthread_mutex_unlock(&g_lock);
        return;
    }
    if (frac > 1.0) frac = 1.0;
    long v = frac <= 0 ? 0 : lround(frac * (double)g_max);
    if (frac > 0 && v < 1) v = 1;
    if (v == last) {
        pthread_mutex_unlock(&g_lock);
        return;
    }
    /* 記録は最初と、点く/消えるときだけ (明るさの変化は毎フレームのことがある) */
    if (last < 0 || (last == 0) != (v == 0)) LOGI("backlight %s: %ld/%ld", g_dir, v, g_max);
    last = v;
    char p[400], buf[32];
    snprintf(p, sizeof p, "%s/brightness", g_dir);
    int fd = open(p, O_WRONLY | O_CLOEXEC);
    if (fd < 0) {
        LOGW("open %s: %s", p, strerror(errno));
        pthread_mutex_unlock(&g_lock);
        return;
    }
    int n = snprintf(buf, sizeof buf, "%ld", v);
    if (write(fd, buf, (size_t)n) < 0) LOGW("write %s: %s", p, strerror(errno));
    close(fd);
    pthread_mutex_unlock(&g_lock);
}

static void set_backlight(int level /* 0..255 */) { set_backlight_frac(level / 255.0); }

/* ---- ColorOS の明るさの見張り */
static void read_cb(void *cookie, const char *name, const char *value, uint32_t serial) {
    (void)name;
    (void)serial;
    snprintf((char *)cookie, PROP_VALUE_MAX, "%s", value);
}

static int prop_read(const char *name, char *out) {
    const prop_info *pi = __system_property_find(name);
    out[0] = 0;
    if (!pi) return -1;
    __system_property_read_callback(pi, read_cb, out);
    return out[0] ? 0 : -1;
}

static void *follow_brightness(void *arg) {
    (void)arg;
    const prop_info *pb;
    while (!(pb = __system_property_find("debug.tracing.screen_brightness"))) sleep(2);
    uint32_t serial = __system_property_serial(pb);
    char v[PROP_VALUE_MAX], s[PROP_VALUE_MAX], m[PROP_VALUE_MAX];
    for (;;) {
        prop_read("debug.tracing.screen_brightness", v);
        double b = strtod(v, NULL);
        /* ColorOS の単位の最大 (通常の明るさの上限。これより上は屋外用の高輝度)。無ければ AOSP の 0.0〜1.0 とみなす */
        double max = prop_read("sys.oplus.multibrightness", m) == 0 ? strtod(m, NULL) : 1.0;
        if (max <= 0) max = 1.0;
        int off = prop_read("debug.tracing.screen_state", s) == 0 && strcmp(s, "1") == 0;
        set_backlight_frac(off ? 0.0 : b / max);
        /* 明るさが変わるか、1 秒たつまで待つ (画面の点灯/消灯は別の値なので、1 秒ごとにも見る) */
        struct timespec to = {1, 0};
        uint32_t ns;
        if (__system_property_wait(pb, serial, &ns, &to)) serial = ns;
    }
    return NULL;
}

static binder_status_t write_ok(AParcel *out) {
    AStatus *st = AStatus_newOk();
    binder_status_t r = AParcel_writeStatusHeader(out, st);
    AStatus_delete(st);
    return r;
}

static binder_status_t on_transact(AIBinder *binder, transaction_code_t code, const AParcel *in, AParcel *out) {
    (void)binder;
    switch (code) {
    case TX_SET_LIGHT_STATE: {
        int32_t id, nonnull, size, color = 0;
        if (AParcel_readInt32(in, &id) != STATUS_OK || AParcel_readInt32(in, &nonnull) != STATUS_OK)
            return STATUS_BAD_VALUE;
        if (!nonnull) return STATUS_UNEXPECTED_NULL;
        int32_t start = AParcel_getDataPosition(in);
        if (AParcel_readInt32(in, &size) != STATUS_OK) return STATUS_BAD_VALUE;
        if (size >= 8) AParcel_readInt32(in, &color); /* HwLightState.color (ほかの項目は使わない) */
        if (size > 0) AParcel_setDataPosition(in, start + size);
        if (id == 0) set_backlight(color & 0xff);
        return write_ok(out);
    }
    case TX_GET_LIGHTS: {
        binder_status_t r = write_ok(out);
        if (r != STATUS_OK) return r;
        AParcel_writeInt32(out, 1);  /* 配列の長さ */
        AParcel_writeInt32(out, 1);  /* null でない印 */
        int32_t start = AParcel_getDataPosition(out);
        AParcel_writeInt32(out, 0);  /* 大きさ (あとで書く) */
        AParcel_writeInt32(out, 0);  /* HwLight.id */
        AParcel_writeInt32(out, 0);  /* HwLight.ordinal */
        AParcel_writeByte(out, LIGHT_TYPE_BACKLIGHT); /* HwLight.type */
        int32_t end = AParcel_getDataPosition(out);
        AParcel_setDataPosition(out, start);
        AParcel_writeInt32(out, end - start);
        AParcel_setDataPosition(out, end);
        return STATUS_OK;
    }
    case TX_GET_INTERFACE_VERSION: {
        binder_status_t r = write_ok(out);
        if (r != STATUS_OK) return r;
        return AParcel_writeInt32(out, INTERFACE_VERSION);
    }
    default:
        return STATUS_UNKNOWN_TRANSACTION;
    }
}

static void *on_create(void *args) { return args; }
static void on_destroy(void *userData) { (void)userData; }

int main(void) {
    AIBinder_Class *cls = AIBinder_Class_define(DESCRIPTOR, on_create, on_destroy, on_transact);
    AIBinder *b = AIBinder_new(cls, NULL);
    AIBinder_markVintfStability(b);
    ABinderProcess_setThreadPoolMaxThreadCount(0);
    binder_exception_t e = AServiceManager_addService(b, INSTANCE);
    if (e != EX_NONE) {
        LOGW("addService %s: %d", INSTANCE, e);
        return 1;
    }
    LOGI("%s ready", INSTANCE);
    pthread_t t;
    if (pthread_create(&t, NULL, follow_brightness, NULL) != 0) LOGW("pthread_create: %s", strerror(errno));
    ABinderProcess_joinThreadPool();
    return 0;
}
