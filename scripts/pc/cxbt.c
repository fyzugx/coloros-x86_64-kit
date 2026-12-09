/*
 * cxbt: PC の Bluetooth (カーネルの hci0。USB の Bluetooth など) を、仮想端末の Bluetooth HAL がつなぐ
 * 「シリアルの Bluetooth (H4)」に見せる橋渡し (ColorOS x86 PC。2026-11-28)。
 *
 * 仮想端末 (Cuttlefish) の Bluetooth HAL (com.google.cf.bt の android.hardware.bluetooth-service.cuttlefish) は
 * --serial で渡されたシリアル (仮想端末では /dev/hvc5。ホストの仮想 Bluetooth) と H4 の形で HCI のパケットをやり取り
 * するだけで、PC の Bluetooth (カーネルの HCI デバイス) は使えない。そこで:
 *   - 疑似端末 (pty) を作り、その相手側を <リンク> (例: /dev/cxbt) として HAL に渡す (vendor.ser.bt-uart)
 *   - hci0 が現れたら、HCI の user channel (HCI_CHANNEL_USER: 1 つのプログラムがコントローラーを独占して生の HCI を
 *     やり取りする窓口。カーネルの Bluetooth の処理 (bluetoothd 用) を通さない) を開く
 *   - pty からの H4 の流れをパケットに切って user channel に書き、user channel から読んだパケットを pty に書く
 *     (user channel のパケットは先頭が H4 の種類のバイトなので、そのまま H4 になる)
 * Bluetooth が無い PC では、pty だけ作って hci0 を待ち続ける (HAL は開けるが、コントローラーが答えないので
 * Android の Bluetooth はオンにならない)。USB の Bluetooth を後から挿したら、Bluetooth を入れ直すと使える。
 *
 *   cxbt <リンク> [hci の番号 (既定 0)]
 * 静的リンクでビルドする (81_build_pc_images.sh。gcc -static)。root で動かす (user channel には CAP_NET_ADMIN が要る)。
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define AF_BLUETOOTH_ 31
#define BTPROTO_HCI_ 1
#define HCI_CHANNEL_USER_ 1
#define HCIDEVDOWN_ _IOW('H', 202, int)
#define AID_BLUETOOTH 1002

struct sockaddr_hci_ {
    sa_family_t hci_family;
    unsigned short hci_dev;
    unsigned short hci_channel;
};

static void say(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void say(const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    /* init の記録 (logcat ではなく dmesg) に残す */
    int k = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    if (k >= 0) {
        dprintf(k, "<6>cxbt: %s\n", buf);
        close(k);
    }
    fprintf(stderr, "cxbt: %s\n", buf);
}

static int write_all(int fd, const uint8_t *p, size_t n) {
    while (n) {
        ssize_t w = write(fd, p, n);
        if (w < 0) {
            if (errno == EINTR || errno == EAGAIN) {
                struct pollfd pf = {fd, POLLOUT, 0};
                poll(&pf, 1, 100);
                continue;
            }
            return -1;
        }
        p += w;
        n -= (size_t)w;
    }
    return 0;
}

/* H4 のパケットの長さ (足りなければ 0、知らない種類なら -1) */
static long h4_len(const uint8_t *b, size_t n) {
    if (n < 1) return 0;
    switch (b[0]) {
    case 0x01: /* コマンド: opcode(2) plen(1) */
        return n < 4 ? 0 : 4 + b[3];
    case 0x02: /* ACL: handle(2) len(2) */
        return n < 5 ? 0 : 5 + (b[3] | (b[4] << 8));
    case 0x03: /* SCO: handle(2) len(1) */
        return n < 4 ? 0 : 4 + b[3];
    case 0x04: /* イベント: code(1) plen(1) (ホストからは来ないはず) */
        return n < 3 ? 0 : 3 + b[2];
    case 0x05: /* ISO: handle(2) len(2, 14 ビット) */
        return n < 5 ? 0 : 5 + ((b[3] | (b[4] << 8)) & 0x3fff);
    default:
        return -1;
    }
}

static int open_user_channel(int dev) {
    int s = socket(AF_BLUETOOTH_, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI_);
    if (s < 0) return -1;
    /* カーネルが起動時に一度オンにしたコントローラー (ファームウェアの読み込み) は、bluetoothd が居ないので数秒で
       自動的にオフになる。まだオンなら下ろす (user channel はオフのコントローラーにしか開けない) */
    ioctl(s, HCIDEVDOWN_, dev);
    struct sockaddr_hci_ a = {AF_BLUETOOTH_, (unsigned short)dev, HCI_CHANNEL_USER_};
    if (bind(s, (struct sockaddr *)&a, sizeof a) < 0) {
        int e = errno;
        close(s);
        errno = e;
        return -1;
    }
    return s;
}

static int hci_present(int dev) {
    char p[64];
    snprintf(p, sizeof p, "/sys/class/bluetooth/hci%d", dev);
    return access(p, F_OK) == 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: cxbt <link> [hci index]\n");
        return 2;
    }
    const char *link = argv[1];
    int dev = argc > 2 ? atoi(argv[2]) : 0;

    int m = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC);
    if (m < 0 || grantpt(m) < 0 || unlockpt(m) < 0) {
        say("pty: %s", strerror(errno));
        return 1;
    }
    const char *sn = ptsname(m);
    /* 相手側を自分でも開いたままにする (HAL が閉じても、こちらが読み取りエラー (EIO) にならないように) */
    int sl = open(sn, O_RDWR | O_NOCTTY | O_CLOEXEC);
    struct termios t;
    if (sl >= 0 && tcgetattr(sl, &t) == 0) {
        cfmakeraw(&t);
        tcsetattr(sl, TCSANOW, &t);
    }
    if (chown(sn, AID_BLUETOOTH, AID_BLUETOOTH) < 0 || chmod(sn, 0660) < 0)
        say("chown %s: %s", sn, strerror(errno));
    unlink(link);
    if (symlink(sn, link) < 0) {
        say("symlink %s -> %s: %s", link, sn, strerror(errno));
        return 1;
    }
    say("%s -> %s (waiting for hci%d)", link, sn, dev);

    int hs = -1;
    uint8_t in[4096 + 8], out[4096 + 8];
    size_t inlen = 0;
    time_t last_try = 0;
    int warned = 0;
    for (;;) {
        if (hs < 0) {
            time_t now = time(NULL);
            if (now - last_try >= 2 && hci_present(dev)) {
                last_try = now;
                hs = open_user_channel(dev);
                if (hs >= 0) {
                    say("hci%d: user channel open", dev);
                    warned = 0;
                } else if (!warned) {
                    say("hci%d: user channel: %s (retrying)", dev, strerror(errno));
                    warned = 1;
                }
            }
        }
        struct pollfd pf[2] = {{m, POLLIN, 0}, {hs, POLLIN, 0}};
        int n = poll(pf, hs >= 0 ? 2 : 1, hs >= 0 ? -1 : 2000);
        if (n < 0) {
            if (errno == EINTR) continue;
            say("poll: %s", strerror(errno));
            return 1;
        }
        if (pf[0].revents & POLLIN) {
            ssize_t r = read(m, in + inlen, sizeof in - inlen);
            if (r > 0) {
                inlen += (size_t)r;
                for (;;) {
                    long l = h4_len(in, inlen);
                    if (l < 0) { /* 知らない種類: 1 バイト捨てて合わせ直す */
                        memmove(in, in + 1, --inlen);
                        continue;
                    }
                    if (l == 0 || (size_t)l > inlen) break;
                    if (hs >= 0 && write(hs, in, (size_t)l) < 0)
                        say("hci write: %s", strerror(errno));
                    memmove(in, in + l, inlen - (size_t)l);
                    inlen -= (size_t)l;
                }
                if (inlen == sizeof in) inlen = 0; /* 壊れた流れ */
            }
        }
        if (hs >= 0 && (pf[1].revents & (POLLIN | POLLERR | POLLHUP))) {
            ssize_t r = read(hs, out, sizeof out);
            if (r > 0) {
                write_all(m, out, (size_t)r);
            } else if (r < 0 && errno != EINTR && errno != EAGAIN) {
                /* USB の Bluetooth が抜かれたなど */
                say("hci%d: %s (closed)", dev, strerror(errno));
                close(hs);
                hs = -1;
            }
        }
    }
}
