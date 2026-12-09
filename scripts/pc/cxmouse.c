/*
 * cxmouse: 仮想マシンの「絶対位置のマウス」を、Android がマウスとして扱える入力に直す常駐プログラム
 * (ColorOS x86 PC。coloros_x86_pc.rc の cx_mouse。2026-11-28)。
 *
 * なぜ要るか:
 *   VMware は、ゲストが VMMouse (カーネルの psmouse の vmmouse 拡張。CONFIG_MOUSE_PS2_VMMOUSE) を使えるときは、マウスの
 *   位置を「絶対位置」(0〜65535) で送る (窓の外へ自由に出入りできる)。カーネルはそれを別の入力
 *   「VirtualPS/2 VMware VMMouse」(ABS_X/ABS_Y と左・右・中ボタン) に出す。QEMU・VirtualBox の USB タブレット、Hyper-V の
 *   マウスも同じ形 (位置が絶対で、タッチ (BTN_TOUCH) も道具 (BTN_TOOL_*) もない)。
 *   Android はこの形の入力を「タッチパッド」とみなし、指 (道具) が触れていないので何もしない。カーソルも動かず、クリックも
 *   効かない (ホイールは VMMouse では相対のマウスのほうに来るので、そこだけ動く)。
 *
 * しくみ (Cuttlefish 版の coloros_x86_mouse と同じ考え方):
 *   1. 当てはまる入力を見つけたら独り占め (EVIOCGRAB) して、Android には直接届かないようにする
 *   2. uinput で「ColorOS x86 Pointer」を作り、位置・ボタン・ホイールを出し直す。この入力はタッチ型 (ABS_X/ABS_Y) で
 *      道具がマウス (BTN_TOOL_MOUSE)、ポインター型 (INPUT_PROP_POINTER) なので、Android はカーソル位置付きのマウスとして
 *      扱い、カーソルをその位置に置く (加速はかからない。PointerChoreographer の「絶対位置のマウス」)
 *   3. 座標は、映っている画面 (DRM の画面。vendor.coloros_x86.screen) の画素の 16 倍の範囲で渡す。仮想マシンの座標も
 *      映っている画面のものなので、回さずに割合のまま直す。Android はポインター型の入力の座標を、縦横を同じ倍率で画面に
 *      合わせる (描画用のタブレットを歪めないため) ので、範囲の縦横比を画面と同じにしないと縦か横がずれる (最初の版は
 *      0〜65535 の正方形にして、縦が 1.8 倍にずれた)。IDC (/odm/usr/idc/ColorOS_x86_Pointer.idc) は
 *      touch.orientationAware = 0。この PC 版は横長の画面を「回転 90 度」で横向きに使い、そのときの Android の入力の
 *      向きは映っている画面と同じになる (パネルの取り付けの向きで回すと、かえってずれた)
 *
 * 当てはまる入力: ABS_X と ABS_Y があり、左ボタン (BTN_LEFT) がある。多点タッチ (ABS_MT_*)・タッチ (BTN_TOUCH)・
 *   ペンや指の道具 (BTN_TOOL_*・BTN_STYLUS)・ゲームパッドのボタン・画面に直接触れる印 (INPUT_PROP_DIRECT)・相対の移動
 *   (REL_X/REL_Y。ふつうのマウスは Android がそのまま扱う) のどれかがあれば当てはまらない。実機の PC のマウス・タッチパッド・
 *   タッチスクリーンは当てはまらないので、何もせずに待つだけ
 *
 * 使い方: cxmouse          (root。init が動かし、止まったら起動し直す)
 *         cxmouse list     当てはまる入力を表示するだけ (調べるとき)
 * ログ   : logcat の cxmouse
 * ビルド : x86_64-linux-android35-clang -O2 -Wall -Wextra -o cxmouse cxmouse.c -llog  (86_build_pc_tools.sh)
 */
#define _GNU_SOURCE
#include <android/log.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>
#include <sys/system_properties.h>
#include <unistd.h>

#ifndef REL_WHEEL_HI_RES
#define REL_WHEEL_HI_RES 0x0b
#endif
#ifndef REL_HWHEEL_HI_RES
#define REL_HWHEEL_HI_RES 0x0c
#endif

#define OUT_NAME "ColorOS x86 Pointer"
#define MAXDEV 8
#define NBITS(n) ((n) / (8 * sizeof(long)) + 1)

static const int kButtons[] = { BTN_LEFT, BTN_RIGHT, BTN_MIDDLE, BTN_SIDE, BTN_EXTRA, BTN_FORWARD, BTN_BACK };
#define NBUTTONS ((int)(sizeof kButtons / sizeof kButtons[0]))
static const int kWheels[] = { REL_WHEEL, REL_HWHEEL, REL_WHEEL_HI_RES, REL_HWHEEL_HI_RES };
#define NWHEELS ((int)(sizeof kWheels / sizeof kWheels[0]))

static int g_log_stderr;
static volatile sig_atomic_t g_stop;

static void logi(const char *fmt, ...)
{
	char buf[512];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(buf, sizeof buf, fmt, ap);
	va_end(ap);
	if (g_log_stderr)
		fprintf(stderr, "cxmouse: %s\n", buf);
	else
		__android_log_write(ANDROID_LOG_INFO, "cxmouse", buf);
}

static int test_bit(const unsigned long *b, int n)
{
	return (b[n / (8 * sizeof(long))] >> (n % (8 * sizeof(long)))) & 1;
}

struct dev {
	char node[32];       /* event3 など */
	char name[96];
	int src, out;
	int xmin, xr, ymin, yr;   /* 元の座標の最小値と幅 */
	int x, y;                 /* 元の座標 (最小値を引いたもの) */
	int moved, inside;
	unsigned pressed;         /* 押しているボタン (kButtons の順のビット) */
	int keys[16][2], nkeys;   /* この区切りのボタン */
	int wheel[NWHEELS];       /* この区切りのホイール */
	int dropped;              /* SYN_DROPPED のあと、次の区切りまで捨てる */
};

static struct dev g_dev[MAXDEV];
static int g_ndev;
static int g_ox, g_oy;   /* 出す座標の最大値 (映っている画面の画素の 16 倍 - 1) */

static int parse_wh(const char *s, int *w, int *h)
{
	char x;
	return sscanf(s, "%d%c%d", w, &x, h) == 3 && (x == 'x' || x == 'X') && *w > 0 && *h > 0;
}

/* 映っている画面の大きさ (cxdisplay と同じ: coloros_x86_gpu.sh が入れる DRM の画面、無ければインストール時の画面) */
static void screen_size(int *w, int *h)
{
	char v[PROP_VALUE_MAX] = "";
	__system_property_get("vendor.coloros_x86.screen", v);
	if (parse_wh(v, w, h))
		return;
	v[0] = 0;
	__system_property_get("ro.boot.coloros_x86.display", v);   /* 例 1920x1080@216 */
	if (parse_wh(v, w, h))
		return;
	*w = 1920;
	*h = 1080;
}

/* 当てはまる入力なら 1 (座標の範囲を *ax・*ay に入れる) */
static int is_abs_mouse(int fd, struct input_absinfo *ax, struct input_absinfo *ay, char *name, size_t namesz)
{
	unsigned long ev[NBITS(EV_MAX)] = { 0 }, keys[NBITS(KEY_MAX)] = { 0 }, abs[NBITS(ABS_MAX)] = { 0 },
		      rel[NBITS(REL_MAX)] = { 0 }, props[NBITS(INPUT_PROP_MAX)] = { 0 };
	name[0] = 0;
	ioctl(fd, EVIOCGNAME(namesz - 1), name);
	if (ioctl(fd, EVIOCGBIT(0, sizeof ev), ev) < 0)
		return 0;
	ioctl(fd, EVIOCGBIT(EV_KEY, sizeof keys), keys);
	ioctl(fd, EVIOCGBIT(EV_ABS, sizeof abs), abs);
	ioctl(fd, EVIOCGBIT(EV_REL, sizeof rel), rel);
	ioctl(fd, EVIOCGPROP(sizeof props), props);
	if (!strcmp(name, OUT_NAME) || !test_bit(ev, EV_ABS) || !test_bit(ev, EV_KEY))
		return 0;
	if (!test_bit(abs, ABS_X) || !test_bit(abs, ABS_Y) || !test_bit(keys, BTN_LEFT))
		return 0;
	if (test_bit(abs, ABS_MT_POSITION_X) || test_bit(abs, ABS_MT_SLOT) || test_bit(props, INPUT_PROP_DIRECT))
		return 0;
	for (int k = BTN_JOYSTICK; k < BTN_DIGI + 0x10; k++)   /* ゲームパッドのボタン・ペンや指の道具・BTN_TOUCH */
		if (test_bit(keys, k))
			return 0;
	if (test_bit(rel, REL_X) || test_bit(rel, REL_Y))
		return 0;
	if (ioctl(fd, EVIOCGABS(ABS_X), ax) < 0 || ioctl(fd, EVIOCGABS(ABS_Y), ay) < 0)
		return 0;
	return ax->maximum > ax->minimum && ay->maximum > ay->minimum;
}

static int create_output(void)
{
	int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0)
		return -1;
	ioctl(fd, UI_SET_EVBIT, EV_KEY);
	ioctl(fd, UI_SET_KEYBIT, BTN_TOUCH);        /* タッチ型の入力として見つけてもらうため (押さない) */
	ioctl(fd, UI_SET_KEYBIT, BTN_TOOL_MOUSE);   /* 道具 = マウス */
	for (int i = 0; i < NBUTTONS; i++)
		ioctl(fd, UI_SET_KEYBIT, kButtons[i]);
	ioctl(fd, UI_SET_EVBIT, EV_REL);
	for (int i = 0; i < NWHEELS; i++)
		ioctl(fd, UI_SET_RELBIT, kWheels[i]);
	ioctl(fd, UI_SET_EVBIT, EV_ABS);
	ioctl(fd, UI_SET_ABSBIT, ABS_X);
	ioctl(fd, UI_SET_ABSBIT, ABS_Y);
	ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_POINTER);   /* 画面に直接触れる入力 (DIRECT) ではなく、ポインター */
	struct uinput_abs_setup a;
	memset(&a, 0, sizeof a);
	a.code = ABS_X;
	a.absinfo.maximum = g_ox;
	if (ioctl(fd, UI_ABS_SETUP, &a) < 0)
		goto fail;
	a.code = ABS_Y;
	a.absinfo.maximum = g_oy;
	if (ioctl(fd, UI_ABS_SETUP, &a) < 0)
		goto fail;
	struct uinput_setup s;
	memset(&s, 0, sizeof s);
	s.id.bustype = BUS_VIRTUAL;
	s.id.version = 1;
	snprintf(s.name, sizeof s.name, "%s", OUT_NAME);
	if (ioctl(fd, UI_DEV_SETUP, &s) < 0 || ioctl(fd, UI_DEV_CREATE) < 0)
		goto fail;
	return fd;
fail:
	close(fd);
	return -1;
}

static void emit(int fd, int type, int code, int value)
{
	struct input_event e;
	memset(&e, 0, sizeof e);
	e.type = (unsigned short)type;
	e.code = (unsigned short)code;
	e.value = value;
	if (write(fd, &e, sizeof e) != (ssize_t)sizeof e) {
		/* uinput が詰まっても止まらない (次の区切りで取り戻す) */
	}
}

static void add_dev(const char *node, int list_only)
{
	if (strncmp(node, "event", 5) != 0)
		return;
	for (int i = 0; i < g_ndev; i++)
		if (!strcmp(g_dev[i].node, node))
			return;
	char path[64];
	snprintf(path, sizeof path, "/dev/input/%s", node);
	int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0)
		return;
	struct input_absinfo ax, ay;
	char name[96];
	if (!is_abs_mouse(fd, &ax, &ay, name, sizeof name)) {
		close(fd);
		return;
	}
	if (list_only) {
		printf("%s: %s (x %d..%d, y %d..%d)\n", node, name, ax.minimum, ax.maximum, ay.minimum, ay.maximum);
		close(fd);
		return;
	}
	if (g_ndev >= MAXDEV) {
		close(fd);
		return;
	}
	struct dev *d = &g_dev[g_ndev];
	memset(d, 0, sizeof *d);
	snprintf(d->node, sizeof d->node, "%s", node);
	snprintf(d->name, sizeof d->name, "%s", name);
	d->src = fd;
	d->xmin = ax.minimum;
	d->xr = ax.maximum - ax.minimum;
	d->ymin = ay.minimum;
	d->yr = ay.maximum - ay.minimum;
	d->x = d->xr / 2;
	d->y = d->yr / 2;
	d->out = create_output();
	if (d->out < 0) {
		logi("%s (%s): cannot create the uinput device: %s", node, name, strerror(errno));
		close(fd);
		return;
	}
	if (ioctl(fd, EVIOCGRAB, (void *)1) < 0) {
		logi("%s (%s): cannot grab it: %s", node, name, strerror(errno));
		ioctl(d->out, UI_DEV_DESTROY);
		close(d->out);
		close(fd);
		return;
	}
	g_ndev++;
	logi("%s (%s, x %d..%d, y %d..%d) -> '%s' (0..%d, 0..%d)", node, name, ax.minimum, ax.maximum, ay.minimum,
	     ay.maximum, OUT_NAME, g_ox, g_oy);
}

/* ボタン・道具を離して、元の入力を Android に返す */
static void release_dev(struct dev *d)
{
	for (int b = 0; b < NBUTTONS; b++)
		if (d->pressed & (1u << b))
			emit(d->out, EV_KEY, kButtons[b], 0);
	if (d->inside)
		emit(d->out, EV_KEY, BTN_TOOL_MOUSE, 0);
	emit(d->out, EV_SYN, SYN_REPORT, 0);
	ioctl(d->src, EVIOCGRAB, (void *)0);
	ioctl(d->out, UI_DEV_DESTROY);
	close(d->out);
	close(d->src);
}

static void flush(struct dev *d)
{
	int wheel = 0;
	for (int i = 0; i < NWHEELS; i++)
		wheel |= d->wheel[i];
	if (d->moved || d->nkeys || wheel) {
		if (!d->inside) {
			/* 道具を当てたまま (窓の外に出た合図は来ないので、離さない) */
			emit(d->out, EV_KEY, BTN_TOOL_MOUSE, 1);
			d->inside = 1;
		}
		if (d->moved) {   /* 元の座標の割合のまま、出す範囲に直す (四捨五入) */
			emit(d->out, EV_ABS, ABS_X, (int)(((long long)d->x * g_ox + d->xr / 2) / d->xr));
			emit(d->out, EV_ABS, ABS_Y, (int)(((long long)d->y * g_oy + d->yr / 2) / d->yr));
		}
		for (int k = 0; k < d->nkeys; k++) {
			for (int b = 0; b < NBUTTONS; b++) {
				if (kButtons[b] != d->keys[k][0])
					continue;
				unsigned bit = 1u << b;
				if (d->keys[k][1] == !!(d->pressed & bit))
					break;   /* 同じ状態 (二重の押す・離す) は送らない */
				emit(d->out, EV_KEY, kButtons[b], d->keys[k][1]);
				if (d->keys[k][1])
					d->pressed |= bit;
				else
					d->pressed &= ~bit;
			}
		}
		for (int i = 0; i < NWHEELS; i++)
			if (d->wheel[i])
				emit(d->out, EV_REL, kWheels[i], d->wheel[i]);
		emit(d->out, EV_SYN, SYN_REPORT, 0);
	}
	d->moved = 0;
	d->nkeys = 0;
	memset(d->wheel, 0, sizeof d->wheel);
}

/* 0: 続ける、-1: 外れた */
static int on_input(struct dev *d)
{
	struct input_event ev[64];
	for (;;) {
		ssize_t n = read(d->src, ev, sizeof ev);
		if (n < 0 && errno == EINTR)
			continue;
		if (n < 0 && errno == EAGAIN)
			return 0;
		if (n <= 0)
			return -1;
		for (ssize_t i = 0; i < n / (ssize_t)sizeof ev[0]; i++) {
			const struct input_event *e = &ev[i];
			if (e->type == EV_SYN) {
				if (e->code == SYN_DROPPED) {
					d->dropped = 1;
				} else if (e->code == SYN_REPORT) {
					if (d->dropped) {   /* 取りこぼした区切りは捨てる (位置は次の区切りで戻る) */
						d->dropped = 0;
						d->moved = 0;
						d->nkeys = 0;
						memset(d->wheel, 0, sizeof d->wheel);
					} else {
						flush(d);
					}
				}
			} else if (d->dropped) {
				continue;
			} else if (e->type == EV_ABS && (e->code == ABS_X || e->code == ABS_Y)) {
				int lo = e->code == ABS_X ? d->xmin : d->ymin, r = e->code == ABS_X ? d->xr : d->yr;
				int v = e->value - lo;
				v = v < 0 ? 0 : v > r ? r : v;
				if (e->code == ABS_X)
					d->x = v;
				else
					d->y = v;
				d->moved = 1;
			} else if (e->type == EV_KEY && e->value != 2) {   /* 押し続けの繰り返し (2) は見ない */
				if (d->nkeys < 16) {
					d->keys[d->nkeys][0] = e->code;
					d->keys[d->nkeys][1] = e->value ? 1 : 0;
					d->nkeys++;
				}
			} else if (e->type == EV_REL) {
				for (int w = 0; w < NWHEELS; w++)
					if (kWheels[w] == e->code)
						d->wheel[w] += e->value;
			}
		}
	}
}

static void on_signal(int sig)
{
	(void)sig;
	g_stop = 1;
}

int main(int argc, char **argv)
{
	int list_only = argc >= 2 && !strcmp(argv[1], "list");
	g_log_stderr = list_only || isatty(2);
	int sw, sh;
	screen_size(&sw, &sh);
	g_ox = sw * 16 - 1;
	g_oy = sh * 16 - 1;
	if (list_only) {
		DIR *dir = opendir("/dev/input");
		struct dirent *de;
		while (dir && (de = readdir(dir)))
			add_dev(de->d_name, 1);
		if (dir)
			closedir(dir);
		printf("screen %dx%d\n", sw, sh);
		return 0;
	}
	struct sigaction sa;
	memset(&sa, 0, sizeof sa);
	sa.sa_handler = on_signal;   /* SA_RESTART なし: 止める合図で poll() から抜ける */
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);

	int ino = inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
	if (ino >= 0)
		inotify_add_watch(ino, "/dev/input", IN_CREATE | IN_ATTRIB);
	DIR *dir = opendir("/dev/input");
	if (dir) {
		struct dirent *de;
		while ((de = readdir(dir)))
			add_dev(de->d_name, 0);
		closedir(dir);
	}
	logi("watching /dev/input (screen %dx%d, %d device(s))", sw, sh, g_ndev);

	while (!g_stop) {
		struct pollfd pf[MAXDEV + 1];
		int n = 0, nd = g_ndev;
		pf[n++] = (struct pollfd){ ino, POLLIN, 0 };
		for (int i = 0; i < nd; i++)
			pf[n++] = (struct pollfd){ g_dev[i].src, POLLIN, 0 };
		int r = poll(pf, (nfds_t)n, -1);
		if (r < 0) {
			if (errno != EINTR)
				sleep(1);
			continue;
		}
		if (pf[0].revents & POLLIN) {
			char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
			ssize_t len = read(ino, buf, sizeof buf);
			for (char *q = buf; len > 0 && q < buf + len;) {
				const struct inotify_event *ie = (const struct inotify_event *)q;
				if (ie->len) {
					usleep(50000);   /* ueventd が作り終え、権限を付け終えるのを少し待つ */
					add_dev(ie->name, 0);
				}
				q += sizeof *ie + ie->len;
			}
		}
		/* 後ろから見る (外れた機器は最後の機器と入れ替えて消すので、まだ見ていない番号はずれない) */
		for (int i = nd - 1; i >= 0; i--) {
			if (!pf[1 + i].revents)
				continue;
			if (on_input(&g_dev[i]) < 0) {
				logi("%s (%s) removed", g_dev[i].node, g_dev[i].name);
				release_dev(&g_dev[i]);
				g_dev[i] = g_dev[--g_ndev];
			}
		}
	}
	for (int i = 0; i < g_ndev; i++)
		release_dev(&g_dev[i]);
	logi("stopped");
	return 0;
}
