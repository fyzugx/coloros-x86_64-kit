// coloros_x86_mouse: ビューアー (WebRTC) のマウスを、Android に「絶対位置のマウス」として渡す常駐プログラム。
//
// なぜ要るか:
//   Cuttlefish の仮想マウス (Cuttlefish Vhost User Mouse 0) は相対移動のマウスで、Android はその移動量に
//   加速 (速く動かすほど大きく動く) をかける。加速を切る設定は、このイメージでは機能フラグがなく効かない。
//   そのため、ブラウザーで指した位置と Android のカーソルの位置を合わせられない。
//
// しくみ:
//   1. 改造したビューアー (scripts/viewer/mouse.js) は、マウスの位置を仮想マウスの「移動量」の欄に
//      ABS_BASE + 画素の位置 として入れて送る (0 は送れないので底上げする)。ボタンとホイールもこの仮想マウスで送る。
//   2. このプログラムは仮想マウスを独り占め (EVIOCGRAB) して読み、Android には直接届かないようにする。
//   3. uinput で「ColorOS x86 Mouse」を作り、位置・ボタン・ホイールを出し直す。この入力は
//      タッチ型 (ABS_X/ABS_Y) で道具がマウス (BTN_TOOL_MOUSE)、ポインター型 (INPUT_PROP_POINTER) なので、
//      Android はカーソル位置付きのマウスとして扱い、カーソルをその位置に置く (加速はかからない)。
//   4. 座標は「パネル本来の向き」で渡す。ビューアーの映像の座標 (= タッチ画面の座標) を、パネルの取り付けの
//      向き (ro.boot.coloros_x86.panel_orientation。横長の画面のタブレットは ORIENTATION_270) で回して直す。
//      IDC (ColorOS_x86_Mouse.idc) の touch.orientationAware = 1 で、Android が画面の回転に合わせて回すので、
//      アプリが画面を横や縦にしても、指した位置にカーソルが来る。
//
// 仮想マウスで届く値の約束 (ビューアーの mouse.js と合わせる):
//   REL_X / REL_Y : ABS_BASE 以上なら位置 (値 - ABS_BASE)。ABS_BASE - 1 は「画面の外に出た」。
//                   それより小さければふつうの相対移動 (ビューアーの「マウスを取り込む」操作など)
//   REL_WHEEL     : 縦ホイール。ブラウザーの画素の単位で、正なら下へ (100 画素 = 1 段)。
//                   HWHEEL_BASE ± 画素 なら横ホイール (正なら右へ)
//   EV_KEY        : BTN_LEFT / BTN_RIGHT / BTN_MIDDLE / BTN_BACK / BTN_FORWARD をそのまま渡す
//
// 使い方: coloros_x86_mouse [ORIENTATION_0|ORIENTATION_90|ORIENTATION_180|ORIENTATION_270]  (パネルの向き。省くと 0)
//   ビルド: gcc -O2 -static -o coloros_x86_mouse coloros_x86_mouse.c (70_build_coloros_x86.sh が行う)
//   起動  : init (coloros_x86_mouse.rc) が root で動かし、止まったら起動し直す
//   ログ  : カーネルのログ (dmesg / kernel.log) に「coloros_x86_mouse:」で出る
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#ifndef REL_WHEEL_HI_RES
#define REL_WHEEL_HI_RES 0x0b
#endif
#ifndef REL_HWHEEL_HI_RES
#define REL_HWHEEL_HI_RES 0x0c
#endif

#define ABS_BASE (1 << 20)
#define HWHEEL_BASE (1 << 21)
#define PX_PER_DETENT 100     // ブラウザーのホイール 1 段の画素
#define HIRES_PER_DETENT 120  // Linux の高精度ホイールの 1 段

static const char *const kSourceName = "Cuttlefish Vhost User Mouse 0";
static const char *const kTouchName = "Cuttlefish Vhost User Multitouch Touchscreen 0";
static const char *const kOutName = "ColorOS x86 Mouse";

static const int kButtons[] = {BTN_LEFT, BTN_RIGHT, BTN_MIDDLE, BTN_SIDE, BTN_EXTRA, BTN_FORWARD, BTN_BACK};

static int g_out = -1;
static int g_src = -1;
static volatile sig_atomic_t g_stop = 0;

static void logmsg(const char *fmt, ...) {
  char buf[256];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof buf, fmt, ap);
  va_end(ap);
  fprintf(stderr, "coloros_x86_mouse: %s\n", buf);
  int k = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
  if (k >= 0) {
    dprintf(k, "<6>coloros_x86_mouse: %s\n", buf);
    close(k);
  }
}

// /dev/input/event* から名前の一致する入力を開く
static int open_by_name(const char *name, int flags) {
  DIR *d = opendir("/dev/input");
  if (!d) return -1;
  int found = -1;
  struct dirent *e;
  while ((e = readdir(d)) != NULL) {
    if (strncmp(e->d_name, "event", 5) != 0) continue;
    char path[300];
    snprintf(path, sizeof path, "/dev/input/%s", e->d_name);
    int fd = open(path, flags | O_CLOEXEC);
    if (fd < 0) continue;
    char n[256] = {0};
    if (ioctl(fd, EVIOCGNAME(sizeof n - 1), n) >= 0 && strcmp(n, name) == 0) {
      found = fd;
      break;
    }
    close(fd);
  }
  closedir(d);
  return found;
}

static void emit(int type, int code, int value) {
  struct input_event ev;
  memset(&ev, 0, sizeof ev);
  ev.type = type;
  ev.code = code;
  ev.value = value;
  if (write(g_out, &ev, sizeof ev) != (ssize_t)sizeof ev) {
    // uinput が詰まっても止まらない (次の出来事で取り戻す)
  }
}

static int create_output(int xmax, int ymax) {
  int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) return -1;
  ioctl(fd, UI_SET_EVBIT, EV_KEY);
  ioctl(fd, UI_SET_KEYBIT, BTN_TOUCH);       // タッチ型の入力として見つけてもらうのに要る (押さない)
  ioctl(fd, UI_SET_KEYBIT, BTN_TOOL_MOUSE);  // 道具 = マウス
  for (size_t i = 0; i < sizeof kButtons / sizeof kButtons[0]; i++) ioctl(fd, UI_SET_KEYBIT, kButtons[i]);
  ioctl(fd, UI_SET_EVBIT, EV_REL);
  ioctl(fd, UI_SET_RELBIT, REL_WHEEL);
  ioctl(fd, UI_SET_RELBIT, REL_HWHEEL);
  ioctl(fd, UI_SET_RELBIT, REL_WHEEL_HI_RES);
  ioctl(fd, UI_SET_RELBIT, REL_HWHEEL_HI_RES);
  ioctl(fd, UI_SET_EVBIT, EV_ABS);
  ioctl(fd, UI_SET_ABSBIT, ABS_X);
  ioctl(fd, UI_SET_ABSBIT, ABS_Y);
  ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_POINTER);  // 画面に直接触れる入力 (DIRECT) ではなく、ポインター
  struct uinput_abs_setup a;
  memset(&a, 0, sizeof a);
  a.code = ABS_X;
  a.absinfo.maximum = xmax;
  if (ioctl(fd, UI_ABS_SETUP, &a) < 0) goto fail;
  a.code = ABS_Y;
  a.absinfo.maximum = ymax;
  if (ioctl(fd, UI_ABS_SETUP, &a) < 0) goto fail;
  struct uinput_setup s;
  memset(&s, 0, sizeof s);
  s.id.bustype = BUS_VIRTUAL;
  s.id.version = 1;
  strncpy(s.name, kOutName, UINPUT_MAX_NAME_SIZE - 1);
  if (ioctl(fd, UI_DEV_SETUP, &s) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) goto fail;
  return fd;
fail:
  close(fd);
  return -1;
}

static int is_button(int code) {
  for (size_t i = 0; i < sizeof kButtons / sizeof kButtons[0]; i++)
    if (kButtons[i] == code) return 1;
  return 0;
}

static void on_signal(int sig) {
  (void)sig;
  g_stop = 1;
}

static int clamp(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }

int main(int argc, char **argv) {
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = on_signal;  // SA_RESTART なし: 止める合図で read() から抜ける
  sigaction(SIGTERM, &sa, NULL);
  sigaction(SIGINT, &sa, NULL);

  for (int i = 0; i < 120 && (g_src = open_by_name(kSourceName, O_RDONLY)) < 0; i++) sleep(1);
  if (g_src < 0) {
    // 仮想マウスのない構成 (古いイメージなど)。終わると init が起動し直し続けるので、ここで待ち続ける
    logmsg("'%s' がない (android-info.txt に mouse=supported が要る)", kSourceName);
    while (!g_stop) pause();
    return 0;
  }
  // 映像の座標の範囲 = タッチ画面の範囲
  int xmax = 1920, ymax = 1080;
  int t = open_by_name(kTouchName, O_RDONLY);
  if (t >= 0) {
    struct input_absinfo ai;
    if (ioctl(t, EVIOCGABS(ABS_MT_POSITION_X), &ai) == 0 && ai.maximum > 0) xmax = ai.maximum;
    if (ioctl(t, EVIOCGABS(ABS_MT_POSITION_Y), &ai) == 0 && ai.maximum > 0) ymax = ai.maximum;
    close(t);
  }
  // パネルの取り付けの向き (0 / 90 / 180 / 270)。90 と 270 では本来の向きの縦横が入れ替わる
  int rot = 0;
  if (argc >= 2) {
    const char *p = strrchr(argv[1], '_');
    rot = atoi(p ? p + 1 : argv[1]);
    if (rot != 90 && rot != 180 && rot != 270) rot = 0;
  }
  int swap = rot == 90 || rot == 270;
  g_out = create_output(swap ? ymax : xmax, swap ? xmax : ymax);
  if (g_out < 0) {
    logmsg("uinput の入力を作れない: %s", strerror(errno));
    return 1;
  }
  if (ioctl(g_src, EVIOCGRAB, (void *)1) < 0) {
    logmsg("仮想マウスを独り占めできない: %s", strerror(errno));
    return 1;
  }
  logmsg("開始: '%s' -> '%s' (映像 0..%d x 0..%d、パネルの向き %d)", kSourceName, kOutName, xmax, ymax, rot);

  int x = xmax / 2, y = ymax / 2;  // いまの位置 (映像の座標)
  int inside = 0;                  // 画面の中にいる (BTN_TOOL_MOUSE を押している)
  // この区切りの移動。webRTC は移動のあとに区切りを送らないので、1 つの区切りに何回分も入ることがある
  // (ビューアーは移動のたびに量 0 のホイールで区切りを送る)。位置は最後の値、相対移動は合計を使う
  int ax = -1, ay = -1, rx = 0, ry = 0, hx = 0, hy = 0, leave_req = 0;
  long wv = 0, wh = 0;         // この区切りのホイール (画素)
  long rem_v = 0, rem_h = 0;   // 高精度に直したときの端数 (画素 x 120 の単位)
  int acc_v = 0, acc_h = 0;    // ふつうのホイール (1 段) に直すための高精度の積み残し
  int keys[16][2];
  int nkeys = 0;
  unsigned pressed = 0;  // 押しているボタン (kButtons の順のビット)

  struct input_event ev[64];
  while (!g_stop) {
    ssize_t n = read(g_src, ev, sizeof ev);
    if (n < 0) {
      if (errno == EINTR) continue;
      logmsg("読み込みの失敗: %s", strerror(errno));
      break;
    }
    for (ssize_t i = 0; i < n / (ssize_t)sizeof ev[0]; i++) {
      const struct input_event *e = &ev[i];
      if (e->type == EV_REL) {
        if (e->code == REL_X || e->code == REL_Y) {
          int v = e->value;
          int *a = e->code == REL_X ? &ax : &ay;
          int *r = e->code == REL_X ? &rx : &ry;
          if (v >= ABS_BASE / 2) {
            if (v - ABS_BASE < 0) {
              leave_req = 1;
            } else {
              *a = v - ABS_BASE;
              leave_req = 0;
            }
            *r = 0;  // 位置が来たら、それより前の相対移動は捨てる
          } else {
            *r += v;
          }
          if (e->code == REL_X) hx = 1; else hy = 1;
        } else if (e->code == REL_WHEEL) {
          if (e->value >= HWHEEL_BASE / 2) wh += e->value - HWHEEL_BASE;
          else wv += e->value;
        }
      } else if (e->type == EV_KEY) {
        if (is_button(e->code) && nkeys < 16) {
          keys[nkeys][0] = e->code;
          keys[nkeys][1] = e->value ? 1 : 0;
          nkeys++;
        }
      } else if (e->type == EV_SYN && e->code == SYN_REPORT) {
        int leave = leave_req, moved = hx || hy;
        if (ax >= 0) x = ax;
        if (ay >= 0) y = ay;
        x += rx;
        y += ry;
        x = clamp(x, 0, xmax);
        y = clamp(y, 0, ymax);
        int out = 0;
        if (leave && !nkeys && !wv && !wh) {
          // 画面の外に出た: 押したままのボタンがなければ、道具を離す (アプリには HOVER_EXIT が届く)
          if (inside && !pressed) {
            emit(EV_KEY, BTN_TOOL_MOUSE, 0);
            inside = 0;
            out = 1;
          }
        } else if (moved || nkeys || wv || wh) {
          if (!inside) {
            emit(EV_KEY, BTN_TOOL_MOUSE, 1);
            inside = 1;
          }
          if (moved && !leave) {  // 映像の座標を、パネル本来の向きの座標に直す
            int nx = x, ny = y;
            if (rot == 90) {
              nx = y;
              ny = xmax - x;
            } else if (rot == 180) {
              nx = xmax - x;
              ny = ymax - y;
            } else if (rot == 270) {
              nx = ymax - y;
              ny = x;
            }
            emit(EV_ABS, ABS_X, nx);
            emit(EV_ABS, ABS_Y, ny);
          }
          for (int k = 0; k < nkeys; k++) {
            emit(EV_KEY, keys[k][0], keys[k][1]);
            for (size_t b = 0; b < sizeof kButtons / sizeof kButtons[0]; b++) {
              if (kButtons[b] != keys[k][0]) continue;
              if (keys[k][1]) pressed |= 1u << b; else pressed &= ~(1u << b);
            }
          }
          if (wv) {  // 下へ (正) は、Linux のホイールでは負
            long t2 = -wv * HIRES_PER_DETENT + rem_v;
            int hr = (int)(t2 / PX_PER_DETENT);
            rem_v = t2 - (long)hr * PX_PER_DETENT;
            if (hr) {
              emit(EV_REL, REL_WHEEL_HI_RES, hr);
              acc_v += hr;
              int det = acc_v / HIRES_PER_DETENT;
              if (det) {
                emit(EV_REL, REL_WHEEL, det);
                acc_v -= det * HIRES_PER_DETENT;
              }
            }
          }
          if (wh) {  // 右へ (正) は、Linux の横ホイールでも正
            long t2 = wh * HIRES_PER_DETENT + rem_h;
            int hr = (int)(t2 / PX_PER_DETENT);
            rem_h = t2 - (long)hr * PX_PER_DETENT;
            if (hr) {
              emit(EV_REL, REL_HWHEEL_HI_RES, hr);
              acc_h += hr;
              int det = acc_h / HIRES_PER_DETENT;
              if (det) {
                emit(EV_REL, REL_HWHEEL, det);
                acc_h -= det * HIRES_PER_DETENT;
              }
            }
          }
          out = 1;
        }
        if (out) emit(EV_SYN, SYN_REPORT, 0);
        ax = ay = -1;
        rx = ry = 0;
        leave_req = 0;
        hx = hy = 0;
        nkeys = 0;
        wv = wh = 0;
      }
    }
  }

  // 終わるときはボタンと道具を離してから、仮想マウスを Android に返す
  for (size_t b = 0; b < sizeof kButtons / sizeof kButtons[0]; b++)
    if (pressed & (1u << b)) emit(EV_KEY, kButtons[b], 0);
  if (inside) emit(EV_KEY, BTN_TOOL_MOUSE, 0);
  emit(EV_SYN, SYN_REPORT, 0);
  ioctl(g_src, EVIOCGRAB, (void *)0);
  ioctl(g_out, UI_DEV_DESTROY);
  logmsg("終了");
  return 0;
}
