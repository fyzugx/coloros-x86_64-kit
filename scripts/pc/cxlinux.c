/*
 * cxlinux: Linux (Debian の chroot) を始める・止める root の常駐プログラム (ColorOS x86 PC。2026-11-28)。
 * アプリ「Linux」(org.coloros_x86.linux) から、抽象名前空間の UNIX ソケット @coloros_x86_linux で 1 行の指示を受け、
 * /odm/bin/cxlinux.sh を root で動かして、その出力 (key=value の行) を返す。
 *   start                    : Linux の土台を始める (始まっていればそのまま) / apps: アプリの一覧を作り直す
 *   app <id> <幅> <高さ> <dpi>: Linux のアプリ 1 つを専用の画面で始める / desktop <幅> <高さ> <dpi>: デスクトップ全体
 *   close <id|desktop>       : そのアプリ (またはデスクトップ) を止める
 *   stop                     : Linux を止める
 *   status                   : 動いているか
 * 指示を受け付けるのは、アプリ「Linux」の uid と root・system・shell (adb) だけ (SO_PEERCRED と /data/system/packages.list)。
 * Android NDK でビルドする (86_build_pc_tools.sh)。init が起動時に動かす (coloros_x86_pc.rc の cx_linux)
 */
#include <errno.h>
#include <signal.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>
#include <android/log.h>

#define SOCK_NAME "coloros_x86_linux"
#define APP_PKG "org.coloros_x86.linux"
#define SCRIPT "/odm/bin/cxlinux.sh"
#define logi(...) __android_log_print(ANDROID_LOG_INFO, "cxlinux", __VA_ARGS__)

static int app_uid(void) {
    FILE *f = fopen("/data/system/packages.list", "re");
    if (!f) return -1;
    char line[512], name[256];
    int uid = -1, u;
    while (fgets(line, sizeof line, f))
        if (sscanf(line, "%255s %d", name, &u) == 2 && !strcmp(name, APP_PKG)) {
            uid = u;
            break;
        }
    fclose(f);
    return uid;
}

/* 許す相手なら、その uid (アプリなら利用者ごとの uid のまま) を返す。だめなら -1 */
static int peer_uid(int fd) {
    struct ucred cr;
    socklen_t l = sizeof cr;
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cr, &l) < 0) return -1;
    int app = (int)(cr.uid % 100000);
    if (app == 0 || app == 1000 || app == 2000) return (int)cr.uid;
    return app == app_uid() ? (int)cr.uid : -1;
}

static void write_all(int fd, const char *s, size_t n) {
    while (n) {
        ssize_t w = write(fd, s, n);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) return;
        s += w;
        n -= (size_t)w;
    }
}

static void say(int fd, const char *s) { write_all(fd, s, strlen(s)); }

/* アプリの id (Linux の .desktop の名前から作ったもの): 英数字と . _ - だけ */
static int valid_id(const char *s) {
    if (!*s) return 0;
    for (; *s; s++)
        if (!((*s >= 'a' && *s <= 'z') || (*s >= 'A' && *s <= 'Z') || (*s >= '0' && *s <= '9') || *s == '.' || *s == '_' || *s == '-'))
            return 0;
    return 1;
}

/* cxlinux.sh を動かし、標準出力をそのままアプリに返す */
static void run_script(int fd, char *const argv[]) {
    int p[2];
    if (pipe(p) < 0) {
        say(fd, "error=pipe\n");
        return;
    }
    pid_t pid = fork();
    if (pid == 0) {
        dup2(p[1], 1);
        dup2(p[1], 2);
        close(p[0]);
        close(p[1]);
        close(fd);
        execv("/system/bin/sh", argv);
        _exit(127);
    }
    close(p[1]);
    char buf[4096];
    ssize_t n;
    while ((n = read(p[0], buf, sizeof buf)) > 0) write_all(fd, buf, (size_t)n);
    close(p[0]);
    int st = 0;
    if (pid > 0) waitpid(pid, &st, 0);
    if (pid < 0 || !WIFEXITED(st) || WEXITSTATUS(st) != 0) say(fd, "error=cxlinux.sh failed\n");
}

static void handle(int fd) {
    int uid = peer_uid(fd);
    if (uid < 0) {
        say(fd, "error=not allowed\n");
        return;
    }
    struct timeval tv = {5, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    char req[160];
    size_t n = 0;
    while (n < sizeof req - 1) {
        ssize_t r = read(fd, req + n, sizeof req - 1 - n);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
        n += (size_t)r;
        if (memchr(req, '\n', n)) break;
    }
    req[n] = 0;
    req[strcspn(req, "\r\n")] = 0;
    int w = 0, h = 0, dpi = 96;
    char uidbuf[16], wb[16], hb[16], db[16], id[101];
    snprintf(uidbuf, sizeof uidbuf, "%d", uid);
    if (sscanf(req, "app %100s %d %d %d", id, &w, &h, &dpi) >= 3 || sscanf(req, "desktop %d %d %d", &w, &h, &dpi) >= 2) {
        int is_app = !strncmp(req, "app ", 4);
        if (w < 320 || h < 200 || w > 8192 || h > 8192 || dpi < 48 || dpi > 480 || (is_app && !valid_id(id))) {
            say(fd, "error=bad size or id\n");
            return;
        }
        snprintf(wb, sizeof wb, "%d", w);
        snprintf(hb, sizeof hb, "%d", h);
        snprintf(db, sizeof db, "%d", dpi);
        if (is_app) {
            logi("app %s %dx%d dpi %d for uid %d", id, w, h, dpi, uid);
            char *argv[] = {"sh", SCRIPT, "app", id, wb, hb, uidbuf, db, NULL};
            run_script(fd, argv);
        } else {
            logi("desktop %dx%d dpi %d for uid %d", w, h, dpi, uid);
            char *argv[] = {"sh", SCRIPT, "desktop", wb, hb, uidbuf, db, NULL};
            run_script(fd, argv);
        }
    } else if (sscanf(req, "close %100s", id) == 1) {
        if (!valid_id(id)) {
            say(fd, "error=bad id\n");
            return;
        }
        logi("close %s (uid %d)", id, uid);
        char *argv[] = {"sh", SCRIPT, "close", id, NULL};
        run_script(fd, argv);
    } else if (!strcmp(req, "start") || !strcmp(req, "apps") || !strcmp(req, "stop") || !strcmp(req, "status") || !req[0]) {
        const char *cmd = req[0] ? req : "status";
        if (strcmp(cmd, "status")) logi("%s (uid %d)", cmd, uid);
        char *argv[] = {"sh", SCRIPT, (char *)cmd, NULL};
        run_script(fd, argv);
    } else {
        say(fd, "error=unknown command (start / app <id> <w> <h> [dpi] / desktop <w> <h> [dpi] / close <id> / apps / stop / status)\n");
    }
}

int main(void) {
    signal(SIGPIPE, SIG_IGN);
    struct sockaddr_un a;
    memset(&a, 0, sizeof a);
    a.sun_family = AF_UNIX;
    memcpy(a.sun_path + 1, SOCK_NAME, strlen(SOCK_NAME));   /* 先頭の 0 = 抽象名前空間 */
    socklen_t al = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + 1 + strlen(SOCK_NAME));
    int ls = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (ls < 0 || bind(ls, (struct sockaddr *)&a, al) < 0 || listen(ls, 4) < 0) {
        logi("socket @%s: %s", SOCK_NAME, strerror(errno));
        return 1;
    }
    logi("ready (@%s)", SOCK_NAME);
    for (;;) {
        int fd = accept4(ls, NULL, NULL, SOCK_CLOEXEC);
        if (fd < 0) {
            if (errno == EINTR) continue;
            sleep(1);
            continue;
        }
        handle(fd);   /* 1 つずつ (始める・止めるが重ならないように) */
        close(fd);
    }
}
