/*
 * cxdisplay: ColorOS x86 (PC) の画面の大きさ。どの解像度の画面でも、文字やボタンの大きさ (拡大/縮小) と
 * Android が描く解像度を自由に変えられるようにする。
 *
 *   拡大/縮小 (scale)   文字・ボタン・ステータスバー・アプリの大きさ (50〜200%)。100% は、画面の短い辺が 800dp
 *                       (タブレット) / 360dp (スマートフォン) になる密度 (インストーラーと同じ式)。Android の密度の
 *                       上書き (wm density) なので、すぐに変わり、文字はぼやけない。ColorOS のランチャーは起動時の
 *                       密度 (ro.sf.lcd_density) で並べるので、ホーム画面のアイコンの大きさは変わらない
 *   描画の解像度 (res)  Android が描く大きさ (起動時の ro.config.size_override)。画面の解像度と違うときは
 *                       SurfaceFlinger が画面いっぱいに拡大・縮小して映す (縦横比が違えば黒い帯)。密度も比例させるので、
 *                       並び方 (dp の大きさ) は変わらない。変えると次の起動から使う (起動中に変えると、起動時の密度で
 *                       並べるランチャーだけが合わなくなり、ホーム画面が崩れる)。
 *                       auto: GPU で描くときは画面と同じ。CPU で描くときは、1920x1200 より大きい画面を、それ以下の
 *                       大きさ (画面の 5/6・3/4・2/3・1/2 のうち入る最大) で描いて拡大する (CPU では大きな画面は重い)
 *   設定は /metadata/coloros_x86/display.conf (暗号化されないので起動の早い段階で読める。初期化しても残る)。
 *   描画の解像度は選んだときの画面だけで使う (違う画面になったら auto に戻る)。拡大/縮小は % なので、どの画面でも同じ割合
 *
 * 使い方 (root):
 *   cxdisplay boot                 起動時 (post-fs-data。system_server より前。coloros_x86_gpu.sh が呼ぶ)。設定と画面の
 *                                  大きさ (vendor.coloros_x86.screen) から ro.sf.lcd_density・ro.config.density_override・
 *                                  ro.config.size_override を決める (WindowManager が起動時に読む)
 *   cxdisplay daemon               常駐 (起動完了後。coloros_x86_pc.rc の cx_display)。キーボード・マウスとアプリからの指示で変える
 *   cxdisplay [status]             今の状態
 *   cxdisplay scale <N|+|-|reset>  拡大/縮小 (%)。すぐに変わる
 *   cxdisplay res <auto|WxH|N%>    描画の解像度。次の起動から
 *   cxdisplay reboot               起動し直す (アプリの「今すぐ再起動する」)
 * キーボード: Ctrl + Alt + ＋ (= ; テンキーの + でも) で拡大、Ctrl + Alt + − で縮小 (10% ずつ)、Ctrl + Alt + 0 で 100%。
 *             Ctrl + Alt を押しながらマウスのホイールでも変わる (5% ずつ)。変えた値はアプリ「画面の大きさ」が小さく表示する
 * ColorOS の設定の「表示サイズ」(小・標準・大) で変えた値も、% に直して取り込む。ColorOS は起動完了のたびに、密度を
 * 「表示サイズ」で最後に選んだ段階へ戻すので、こちらで変えた密度がその一覧の何番目かを ColorOS の記録
 * (display_density_index_manual) に入れて、戻されないようにする
 * 常駐中は、消えた画面をキーボード・マウス・タッチパッドで点ける (PS/2 の機器やタッチパッドでは Android が点けないため。
 * 下の「消えた画面を入力で点ける」)
 * アプリ「画面の大きさ」(org.coloros_x86.display) とは、抽象名前空間の UNIX ソケット @coloros_x86_display で 1 行ずつ話す
 *
 * ビルド: x86_64-linux-android35-clang -O2 -Wall -Wextra -o cxdisplay cxdisplay.c -llog  (86_build_pc_tools.sh)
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
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/system_properties.h>
#include <sys/time.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define CONF_DIR "/metadata/coloros_x86"
#define CONF_FILE CONF_DIR "/display.conf"
#define SOCK_NAME "coloros_x86_display"
#define APP_PKG "org.coloros_x86.display"
#define CMD "/system/bin/cmd"
#define SCALE_MIN 50
#define SCALE_MAX 200
#define SOFT_LIMIT (1920L * 1200)   /* CPU で描くときの「自動」の上限 (画素数) */
#define CHECK_MS 15000              /* ほかの場所 (ColorOS の表示サイズなど) で変えた密度を見に行く間隔 */

static int daemon_mode;

static void logi(const char *fmt, ...)
{
	char buf[512];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(buf, sizeof buf, fmt, ap);
	va_end(ap);
	if (daemon_mode)
		__android_log_write(ANDROID_LOG_INFO, "cxdisplay", buf);
	else
		fprintf(stderr, "cxdisplay: %s\n", buf);
}

/* ---------------------------------------------------------------- プロパティ */
static void prop(const char *k, char *v)
{
	v[0] = 0;
	__system_property_get(k, v);
}

static int prop_int(const char *k, int def)
{
	char v[PROP_VALUE_MAX];
	prop(k, v);
	return v[0] ? atoi(v) : def;
}

static void setprop(const char *k, const char *v)
{
	if (__system_property_set(k, v) != 0)
		logi("setprop %s %s failed", k, v);
}

static int parse_wh(const char *s, int *w, int *h)
{
	char x;
	return sscanf(s, "%d%c%d", w, &x, h) == 3 && (x == 'x' || x == 'X' || x == ',') && *w > 0 && *h > 0;
}

/* ---------------------------------------------------------------- 設定 */
struct conf {
	int scale;           /* 拡大/縮小 (%) */
	char res[24];        /* 描画の解像度: auto / WxH / N% */
	char res_screen[24]; /* res を選んだときの画面 (違う画面では auto) */
	int last_base;       /* 前回の 100% の密度 (ColorOS の表示サイズで変えた密度を % に直すため) */
	int density;         /* last_base のときの密度そのもの (ColorOS の表示サイズの 182 などは % に直すと 1 ずれるため) */
};

static void conf_load(struct conf *c)
{
	memset(c, 0, sizeof *c);
	c->scale = 100;
	strcpy(c->res, "auto");
	FILE *f = fopen(CONF_FILE, "re");
	if (!f)
		return;
	char line[128];
	while (fgets(line, sizeof line, f)) {
		line[strcspn(line, "\r\n")] = 0;
		char *eq = strchr(line, '=');
		if (!eq || line[0] == '#')
			continue;
		*eq = 0;
		const char *v = eq + 1;
		if (!strcmp(line, "scale"))
			c->scale = atoi(v);
		else if (!strcmp(line, "res"))
			snprintf(c->res, sizeof c->res, "%s", v);
		else if (!strcmp(line, "res_screen"))
			snprintf(c->res_screen, sizeof c->res_screen, "%s", v);
		else if (!strcmp(line, "last_base"))
			c->last_base = atoi(v);
		else if (!strcmp(line, "density"))
			c->density = atoi(v);
	}
	fclose(f);
	if (c->scale < SCALE_MIN || c->scale > SCALE_MAX)
		c->scale = 100;
	if (!c->res[0])
		strcpy(c->res, "auto");
}

static void conf_save(const struct conf *c)
{
	mkdir(CONF_DIR, 0755);
	int fd = open(CONF_FILE ".new", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd < 0) {
		logi("cannot write %s: %s", CONF_FILE ".new", strerror(errno));
		return;
	}
	dprintf(fd, "# cxdisplay: 拡大/縮小 (%%) と描画の解像度 (auto / WxH / N%%)\n"
		    "scale=%d\nres=%s\nres_screen=%s\nlast_base=%d\ndensity=%d\n",
		c->scale, c->res, c->res_screen, c->last_base, c->density);
	fsync(fd);
	close(fd);
	if (rename(CONF_FILE ".new", CONF_FILE) < 0)
		logi("rename %s: %s", CONF_FILE, strerror(errno));
}

/* ---------------------------------------------------------------- 画面と計算 */
struct screen {
	int w, h;   /* 画面の解像度 (DRM のモード。ふつうは横長) */
	int swap;   /* Android の自然な向きが 90 度回っている (横長の画面をタブレットとして使うとき) */
	int phone;  /* スマートフォンの UI */
	int gpu;    /* GPU で描く (vendor.coloros_x86.gpu.state=gpu) */
};

static void screen_get(struct screen *s)
{
	char v[PROP_VALUE_MAX];
	prop("vendor.coloros_x86.screen", v);   /* coloros_x86_gpu.sh display が入れる */
	if (!parse_wh(v, &s->w, &s->h)) {
		prop("ro.boot.coloros_x86.display", v);   /* インストール時の画面 (例 1920x1080@216) */
		if (!parse_wh(v, &s->w, &s->h)) {
			s->w = 1920;
			s->h = 1080;
		}
	}
	prop("ro.surface_flinger.primary_display_orientation", v);
	s->swap = strstr(v, "90") != NULL || strstr(v, "270") != NULL;
	prop("ro.boot.coloros_x86.device_type", v);
	s->phone = !strcmp(v, "phone");
	prop("vendor.coloros_x86.gpu.state", v);
	s->gpu = !strcmp(v, "gpu");
}

static int short_side(int w, int h)
{
	return w < h ? w : h;
}

/* 100% の密度 (インストーラー・coloros_x86_gpu.sh と同じ式) */
static int base_density(int w, int h, int phone)
{
	int s = short_side(w, h);
	return phone ? (s * 4 + 45) / 90 * 10 : (s * 2 + 5) / 10;
}

/* 拡大の上限: 画面の短い辺が 320dp を下回らない (Android のアプリが想定する最小) */
static int max_scale(int base, int w, int h)
{
	int m = short_side(w, h) / 2 * 100 / base / 5 * 5;
	return m < SCALE_MIN ? SCALE_MIN : m > SCALE_MAX ? SCALE_MAX : m;
}

static int clamp_scale(int s, int base, int w, int h)
{
	int hi = max_scale(base, w, h);
	return s < SCALE_MIN ? SCALE_MIN : s > hi ? hi : s;
}

static int density_for(int base, int scale)
{
	return (base * scale + 50) / 100;
}

/* ColorOS の設定の「表示サイズ」の段階 (AOSP の SettingsLib の DisplayDensityUtils と同じ作り): 小 1 つ・標準 (100% の密度)・
 * 大 3 つまで。設定アプリの fraction は AOSP と同じ (最小 85%・間隔 9%・最大 150%。最大は画面の短い辺が 320dp を下回らない
 * ところまで)。Java の float と同じ結果になるように float で計算する (例: 216 の大の 1 段目は 252 ではなく 250)。
 * 9% はリソースの小数の形 (23 ビット) にした値。段階の数を返す */
static int zoom_levels(int base, int w, int h, int lv[5])
{
	const float max_scale_dimen = 1.5f, min_scale = 0.85f, min_interval = 754975 / 8388608.0f;
	int max_density = 160 * short_side(w, h) / 320;
	float max_scale = max_density / (float)base;
	if (max_scale > max_scale_dimen)
		max_scale = max_scale_dimen;
	float nl = (max_scale - 1) / min_interval, ns = (1 - min_scale) / min_interval;
	int n_larger = (int)(nl < 0 ? 0 : nl > 3 ? 3 : nl);
	int n_smaller = (int)(ns < 0 ? 0 : ns > 1 ? 1 : ns);
	int n = 0;
	if (n_smaller > 0) {
		float interval = (1 - min_scale) / n_smaller;
		for (int i = n_smaller - 1; i >= 0; i--)
			lv[n++] = ((int)(base * (1 - (i + 1) * interval))) & ~1;
	}
	lv[n++] = base;
	if (n_larger > 0) {
		float interval = (max_scale - 1) / n_larger;
		for (int i = 0; i < n_larger; i++)
			lv[n++] = ((int)(base * (1 + (i + 1) * interval))) & ~1;
	}
	return n;
}

/* density が「表示サイズ」の何番目に当たるか。どの段階でもなければ「カスタム」(一覧の最後に足される番号)。
 * 同じ密度の段階が 2 つあれば後ろのほう (DisplayDensityUtils と同じ) */
static int zoom_index(int base, int density, int w, int h)
{
	int lv[5], n = zoom_levels(base, w, h, lv), found = n;
	for (int i = 0; i < n; i++)
		if (lv[i] == density)
			found = i;
	return found;
}

/* 描画の解像度の候補: 画面の 1/2・2/3・3/4・5/6・1・4/3・3/2・5/3・2 倍 (16:9 なら 960x540〜3840x2160 のよくある大きさ) */
static const int FR[][2] = { { 1, 2 }, { 2, 3 }, { 3, 4 }, { 5, 6 }, { 1, 1 }, { 4, 3 }, { 3, 2 }, { 5, 3 }, { 2, 1 } };
#define NFR ((int)(sizeof FR / sizeof FR[0]))

static void frac(int w, int h, int i, int *ow, int *oh)
{
	*ow = (int)(((long)w * FR[i][0] * 2 + FR[i][1]) / (2L * FR[i][1])) & ~1;
	*oh = (int)(((long)h * FR[i][0] * 2 + FR[i][1]) / (2L * FR[i][1])) & ~1;
}

static int size_ok(int w, int h, const struct screen *s)
{
	return w >= 320 && h >= 320 && w <= 7680 && h <= 7680 && w <= s->w * 2 + 2 && h <= s->h * 2 + 2;
}

/* res (auto / WxH / N%) をこの画面での大きさにする。0: auto、1: 大きさ、-1: 使えない値 */
static int parse_res(const char *res, const struct screen *s, int *w, int *h)
{
	if (!strcmp(res, "auto"))
		return 0;
	char *end;
	long n = strtol(res, &end, 10);
	if (end != res && *end == '%' && end[1] == 0) {
		if (n < 25 || n > 200)
			return -1;
		*w = (int)(s->w * n / 100) & ~1;
		*h = (int)(s->h * n / 100) & ~1;
	} else if (!parse_wh(res, w, h)) {
		return -1;
	} else if (*w != *h && (*w > *h) != (s->w > s->h)) {
		int t = *w;   /* 画面の向きにそろえる */
		*w = *h;
		*h = t;
	}
	return size_ok(*w, *h, s) ? 1 : -1;
}

static void auto_size(const struct screen *s, int *w, int *h)
{
	*w = s->w;
	*h = s->h;
	if (s->gpu || (long)s->w * s->h <= SOFT_LIMIT)
		return;
	for (int i = 3; i >= 0; i--) {   /* 5/6・3/4・2/3・1/2 の順に、入る最大 */
		frac(s->w, s->h, i, w, h);
		if ((long)*w * *h <= SOFT_LIMIT)
			return;
	}
}

struct plan {
	int w, h;      /* 描画の解像度 (画面の向き) */
	int base;      /* 100% の密度 */
	int scale;     /* 拡大/縮小 (%) */
	int density;   /* 使う密度 */
	const char *why;
};

static void make_plan(const struct conf *c, const struct screen *s, struct plan *p)
{
	char cur[24];
	snprintf(cur, sizeof cur, "%dx%d", s->w, s->h);
	int r = -1;
	p->why = "auto";
	if (strcmp(c->res, "auto") != 0 && c->res_screen[0] && strcmp(c->res_screen, cur) != 0)
		p->why = "auto (chosen on another screen)";
	else if ((r = parse_res(c->res, s, &p->w, &p->h)) == 1)
		p->why = c->res;
	else if (r < 0)
		p->why = "auto (unusable setting)";
	if (r != 1)
		auto_size(s, &p->w, &p->h);
	p->base = base_density(p->w, p->h, s->phone);
	p->scale = clamp_scale(c->scale, p->base, p->w, p->h);
	p->density = density_for(p->base, p->scale);
	/* 取り込んだ密度 (ColorOS の表示サイズの 182 など) は、100% の密度が同じならそのまま使う */
	if (c->density > 0 && c->last_base == p->base && abs(c->density - p->density) <= 1)
		p->density = c->density;
}

/* Android の自然な向き (wm size・ro.config.size_override はこの向きで書く) */
static void natural(const struct screen *s, int w, int h, int *nw, int *nh)
{
	*nw = s->swap ? h : w;
	*nh = s->swap ? w : h;
}

/* ---------------------------------------------------------------- boot */
static int cmd_boot(void)
{
	struct conf c;
	struct screen s;
	struct plan p;
	conf_load(&c);
	screen_get(&s);
	make_plan(&c, &s, &p);
	char v[PROP_VALUE_MAX];
	/* 100% の密度。ランチャーはこれで並べる (DisplayMetrics.DENSITY_DEVICE_STABLE) */
	snprintf(v, sizeof v, "%d", p.base);
	setprop("ro.sf.lcd_density", v);
	/* 拡大/縮小した密度と描画の解像度。WindowManager が起動時 (displayReady) に、Android 自身の記録
	 * (Settings の display_density_forced・display_size_forced) が無ければ使う */
	snprintf(v, sizeof v, "%d", p.density);
	setprop("ro.config.density_override", v);
	if (p.w != s.w || p.h != s.h) {
		int nw, nh;
		natural(&s, p.w, p.h, &nw, &nh);
		snprintf(v, sizeof v, "%d,%d", nw, nh);
		setprop("ro.config.size_override", v);
	}
	snprintf(v, sizeof v, "%dx%d@%d", p.w, p.h, p.base);
	setprop("vendor.coloros_x86.display", v);
	/* Android が wm density / wm size で覚えた画面ごとの上書きは使わせない (設定はこちらが持つ) */
	unlink("/data/system/display_settings.xml");
	printf("screen %dx%d (%s), drawn at %dx%d (%s), density %d = %d x %d%%\n", s.w, s.h,
	       s.gpu ? "GPU" : "CPU", p.w, p.h, p.why, p.density, p.base, p.scale);
	return 0;
}

/* ---------------------------------------------------------------- 常駐: Android のコマンド */
static struct conf g_conf;
static struct screen g_scr;
static int g_w, g_h, g_base;   /* 今の描画の解像度と、その 100% の密度 */
static int g_boot_density;     /* ro.sf.lcd_density (wm density reset で戻る値) */
static int g_last_density;     /* 最後に見た・入れた密度 */
static int g_app_uid = -1;

/* argv を実行して、標準出力を out に入れる。戻り値は終了コード */
static int run(char *out, size_t outsz, const char *const argv[])
{
	int p[2];
	if (out && outsz)
		out[0] = 0;
	if (pipe2(p, O_CLOEXEC) < 0)
		return -1;
	pid_t pid = fork();
	if (pid < 0) {
		close(p[0]);
		close(p[1]);
		return -1;
	}
	if (pid == 0) {
		int dn = open("/dev/null", O_RDWR);
		dup2(dn, 0);
		dup2(p[1], 1);
		dup2(dn, 2);
		execv(argv[0], (char *const *)argv);
		_exit(127);
	}
	close(p[1]);
	size_t n = 0;
	for (;;) {
		char buf[512];
		ssize_t r = read(p[0], buf, sizeof buf);
		if (r < 0 && errno == EINTR)
			continue;
		if (r <= 0)
			break;
		if (out && outsz) {
			size_t k = (size_t)r;
			if (k > outsz - 1 - n)
				k = outsz - 1 - n;
			memcpy(out + n, buf, k);
			n += k;
		}
	}
	if (out && outsz)
		out[n] = 0;
	close(p[0]);
	int st = 0;
	while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {
	}
	return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

#define RUN(out, ...) run(out, sizeof(out), (const char *const[]){ CMD, __VA_ARGS__, NULL })
#define RUN0(...) run(NULL, 0, (const char *const[]){ CMD, __VA_ARGS__, NULL })

/* 今の密度 (wm density の Override、無ければ Physical) */
static int live_density(void)
{
	char out[256];
	RUN(out, "window", "density");
	const char *o = strstr(out, "Override density:");
	if (o)
		return atoi(o + 17);
	o = strstr(out, "Physical density:");
	return o ? atoi(o + 17) : 0;
}

/* 今の描画の解像度 (画面の向きで) */
static int live_size(int *w, int *h)
{
	char out[256];
	int nw, nh;
	RUN(out, "window", "size");
	const char *o = strstr(out, "Override size:");
	if (!o)
		o = strstr(out, "Physical size:");
	if (!o || !parse_wh(strchr(o, ':') + 1, &nw, &nh))
		return 0;
	*w = g_scr.swap ? nh : nw;
	*h = g_scr.swap ? nw : nh;
	return 1;
}

static void settings_get(const char *ns, const char *key, char *v, size_t n)
{
	char out[128];
	RUN(out, "settings", "get", ns, key);
	out[strcspn(out, "\r\n")] = 0;
	snprintf(v, n, "%s", strcmp(out, "null") ? out : "");
}

static void set_density(int d)
{
	char v[16];
	if (d == g_boot_density) {
		RUN0("window", "density", "reset");
	} else {
		snprintf(v, sizeof v, "%d", d);
		RUN0("window", "density", v);
	}
	/* Android 自身の記録は次の起動でこちらより優先されるので消す (起動時は ro.config.density_override を使わせる) */
	RUN0("settings", "delete", "secure", "display_density_forced");
	g_last_density = d;
}

/* 文はアプリが Android の言語で作る (2026-12-03 から。英語・日本語) */
static void osd(int scale)
{
	char t[16];
	snprintf(t, sizeof t, "%d", scale);
	RUN0("activity", "broadcast", "--user", "0", "-a", APP_PKG ".OSD", "-n", APP_PKG "/.OsdReceiver", "--ei", "scale", t);
}

/* ColorOS の設定 (com.android.settings) は起動完了のたびに (SettingsReceiver → SettingsUtils.restorePhoneDisplayDensity)、
 * 今の密度の「表示サイズ」の番号が、最後に選ばれた番号 (Settings.System の display_density_index_manual。選んでいなければ
 * 1 = 標準) と違えば、その番号の密度に戻す (標準なら上書きを消す)。こちらで変えた密度 (120% など) が起動のたびに戻され
 * ないように、次の起動の密度の番号を入れておく (段階に無い密度は「カスタム」の番号になり、ColorOS は何もしない) */
static void sync_zoom_index(void)
{
	struct plan p;
	char want[16], cur[32];
	make_plan(&g_conf, &g_scr, &p);
	snprintf(want, sizeof want, "%d", zoom_index(p.base, p.density, p.w, p.h));
	settings_get("system", "display_density_index_manual", cur, sizeof cur);
	if (strcmp(cur, want) != 0) {
		RUN0("settings", "put", "system", "display_density_index_manual", want);
		logi("ColorOS display size index %s -> %s (density %d, 100%% = %d at %dx%d)", cur[0] ? cur : "unset", want,
		     p.density, p.base, p.w, p.h);
	}
}

static int current_scale(void)
{
	int d = live_density();
	return d > 0 ? (d * 100 + g_base / 2) / g_base : g_conf.scale;
}

static int apply_scale(int scale, int show)
{
	scale = clamp_scale(scale, g_base, g_w, g_h);
	int d = density_for(g_base, scale);
	set_density(d);
	g_conf.scale = scale;
	g_conf.last_base = g_base;
	g_conf.density = d;
	conf_save(&g_conf);
	logi("scale %d%%: density %d (100%% = %d at %dx%d)", scale, d, g_base, g_w, g_h);
	if (show)
		osd(scale);
	sync_zoom_index();
	return scale;
}

/* 描画の解像度は次の起動から使う。起動中に変えると、ランチャー (起動時の密度で並べる) だけが新しい解像度に
 * 合わず、ホーム画面が崩れるため (起動時なら ro.sf.lcd_density も新しい解像度に合わせられる) */
static const char *set_res(const char *res)
{
	struct conf c = g_conf;
	int w, h;
	snprintf(c.res, sizeof c.res, "%s", res);
	int r = parse_res(c.res, &g_scr, &w, &h);
	if (r < 0)
		return "unusable resolution";
	if (r == 0)
		c.res_screen[0] = 0;
	else
		snprintf(c.res_screen, sizeof c.res_screen, "%dx%d", g_scr.w, g_scr.h);
	g_conf = c;
	conf_save(&g_conf);
	struct plan p;
	make_plan(&g_conf, &g_scr, &p);
	logi("resolution %s: drawn at %dx%d from the next start (now %dx%d)", c.res, p.w, p.h, g_w, g_h);
	sync_zoom_index();
	return NULL;
}

/* ColorOS の設定の「表示サイズ」などで変わった密度 d (そのときの 100% は ref) を、% に直して取り込む */
static void adopt_density(int d, int ref)
{
	int scale = clamp_scale((d * 100 + ref / 2) / ref, g_base, g_w, g_h);
	int want = density_for(g_base, scale);
	logi("density %d set elsewhere (100%% = %d): scale %d%%", d, ref, scale);
	g_conf.scale = scale;
	if (want - d > 1 || d - want > 1) {
		set_density(want);   /* 画面や描画の解像度が変わった・範囲の外: この画面で同じ割合にする */
		g_conf.density = want;
	} else {
		/* そのまま使う (入れ直すと、画面の並べ直しが 1 回むだに起きる)。Android の記録だけ消す。
		 * 次の起動でも同じ密度にする (% に直すと 1 ずれることがある) */
		RUN0("settings", "delete", "secure", "display_density_forced");
		g_last_density = d;
		g_conf.density = d;
	}
	g_conf.last_base = g_base;
	conf_save(&g_conf);
	sync_zoom_index();
}

static void reconcile(void)
{
	char v[64];
	int w, h;
	/* 今の描画の解像度は、実際の値から取る (ふつうは起動時に決めた設定どおり。常駐が起動中に起動し直したとき、
	 * 設定を変えたあとの「次の起動から」の値をここで当てると、ホーム画面が崩れる) */
	if (live_size(&w, &h)) {
		g_w = w;
		g_h = h;
		g_base = base_density(w, h, g_scr.phone);
	}
	/* 前回の起動中に ColorOS の表示サイズで変えた値は Android の記録に残り、起動時にこちらより優先された */
	settings_get("secure", "display_density_forced", v, sizeof v);
	if (atoi(v) > 0)
		adopt_density(atoi(v), g_conf.last_base > 0 ? g_conf.last_base : g_base);
	/* wm size の記録 (adb などで変えたもの) は消して、次の起動からはこちらの描画の解像度を使わせる */
	settings_get("global", "display_size_forced", v, sizeof v);
	if (v[0]) {
		logi("removed display_size_forced %s (next start: our drawing size)", v);
		RUN0("settings", "delete", "global", "display_size_forced");
	}
	g_last_density = live_density();
	g_conf.last_base = g_base;
	g_conf.density = g_last_density;
	conf_save(&g_conf);
	/* ColorOS が起動完了のあと (数秒〜十数秒後) に「表示サイズ」の段階へ戻さないように (最初の起動・画面が変わったとき) */
	sync_zoom_index();
}

static void status(char *out, size_t n)
{
	int d = live_density();
	int scale = d > 0 ? (d * 100 + g_base / 2) / g_base : g_conf.scale;
	int dw = g_w, dh = g_h, aw, ah;
	live_size(&dw, &dh);
	auto_size(&g_scr, &aw, &ah);
	struct plan next;
	make_plan(&g_conf, &g_scr, &next);
	char opts[400] = "";
	for (int i = 0; i < NFR; i++) {
		int w, h;
		frac(g_scr.w, g_scr.h, i, &w, &h);
		if (size_ok(w, h, &g_scr))
			snprintf(opts + strlen(opts), sizeof opts - strlen(opts), "%s%dx%d", opts[0] ? "," : "", w, h);
	}
	/* ColorOS の「表示サイズ」の番号: 次の起動の密度の番号と、ColorOS が起動完了のときに見る記録 (同じなら戻されない) */
	char zi[32];
	settings_get("system", "display_density_index_manual", zi, sizeof zi);
	/* drawn: 今の描画の解像度、next: 次の起動からの描画の解像度 (res を変えたあと、再起動するまで drawn と違う) */
	snprintf(out, n,
		 "screen=%dx%d\ndrawn=%dx%d\nnext=%dx%d\nauto=%dx%d\nres=%s\nrendering=%s\nbase=%d\ndensity=%d\n"
		 "scale=%d\nscale_min=%d\nscale_max=%d\nres_options=%s\nnext_density=%d\nzoom_index=%d\nzoom_index_setting=%s\n",
		 g_scr.w, g_scr.h, dw, dh, next.w, next.h, aw, ah, g_conf.res, g_scr.gpu ? "gpu" : "cpu", g_base, d,
		 scale, SCALE_MIN, max_scale(g_base, g_w, g_h), opts, next.density,
		 zoom_index(next.base, next.density, next.w, next.h), zi[0] ? zi : "unset");
}

/* ---------------------------------------------------------------- 常駐: キーボードとマウス */
#define MAXDEV 32
#define M_CTRL 1
#define M_ALT 2
#define M_META 4
struct dev {
	int fd;
	unsigned mods;
	int absmouse;   /* 絶対位置のマウス (道具がマウス。cxmouse の「ColorOS x86 Pointer」): 位置 (EV_ABS) の動きでも点ける */
	char name[16];
};
static struct dev devs[MAXDEV];
static int ndev;
static int pending = -1;       /* キーで決めた、まだ入れていない拡大/縮小 */
static long long pending_at;   /* それを入れる時刻 (続けて押す間は待つ) */
static int want_reboot;        /* アプリの「今すぐ再起動する」 */

static long long now_ms(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

static int test_bit(const unsigned long *b, int n)
{
	return (b[n / (8 * sizeof(long))] >> (n % (8 * sizeof(long)))) & 1;
}

/* ---------------------------------------------------------------- 常駐: 消えた画面を入力で点ける
 * Android は、USB などの外付けのキーボードのキーやマウスのクリックでは消えた画面を点けるが、PS/2 のキーボードと
 * マウス (ノート PC の内蔵キーボード・VMware などの仮想マシン) やタッチパッドは本体の一部とみなして、押しても
 * 動かしても点けない。ロック画面は 10 秒で暗くなるので、起動したあと触らずにいると、もう画面を戻せなくなる。
 * 画面が消えているとき (debug.tracing.screen_state が 2 = 点灯 以外。DisplayPowerController が入れる) に
 * キー・ボタン・マウスの移動があったら、uinput の機器「ColorOS x86 wake」から KEY_WAKEUP を 1 回送る
 * (Android の KEYCODE_WAKEUP。どの機器から来ても画面を点ける。点いているときに送っても何も起きない) */
#define WAKE_DEV_NAME "ColorOS x86 wake"
static int g_wake_fd = -1;
static long long g_wake_checked;   /* 最後に画面の状態を見た時刻 */
static long long g_woke;           /* 最後に起こした時刻 */

static void wake_open(void)
{
	int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0) {
		logi("uinput: %s (the screen is woken with the input command instead)", strerror(errno));
		return;
	}
	struct uinput_setup s;
	memset(&s, 0, sizeof s);
	s.id.bustype = BUS_VIRTUAL;
	s.id.version = 1;
	snprintf(s.name, sizeof s.name, "%s", WAKE_DEV_NAME);
	if (ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0 || ioctl(fd, UI_SET_KEYBIT, KEY_WAKEUP) < 0 ||
	    ioctl(fd, UI_DEV_SETUP, &s) < 0 || ioctl(fd, UI_DEV_CREATE) < 0) {
		logi("uinput %s: %s (the screen is woken with the input command instead)", WAKE_DEV_NAME, strerror(errno));
		close(fd);
		return;
	}
	g_wake_fd = fd;
}

static void wake_emit(int type, int code, int value)
{
	struct input_event e;
	memset(&e, 0, sizeof e);
	e.type = (unsigned short)type;
	e.code = (unsigned short)code;
	e.value = value;
	if (write(g_wake_fd, &e, sizeof e) != (ssize_t)sizeof e)
		logi("uinput write: %s", strerror(errno));
}

/* 人の操作 (キーやボタンを押した・マウスを動かした) があったとき。画面が消えていれば点ける */
static void wake_on_input(void)
{
	long long now = now_ms();
	if (now - g_wake_checked < 250 || now - g_woke < 1500)
		return;   /* 続けて来る入力 (マウスの移動など) と、点けたばかりで画面がまだ点いていない間は見ない */
	g_wake_checked = now;
	char v[PROP_VALUE_MAX];
	prop("debug.tracing.screen_state", v);
	/* Display.STATE_OFF (1)・DOZE (3)・DOZE_SUSPEND (4)・ON_SUSPEND (6) のとき。分からないとき (空) は何もしない */
	if (v[1] || !(v[0] == '1' || v[0] == '3' || v[0] == '4' || v[0] == '6'))
		return;
	g_woke = now;
	if (g_wake_fd >= 0) {
		wake_emit(EV_KEY, KEY_WAKEUP, 1);
		wake_emit(EV_SYN, SYN_REPORT, 0);
		wake_emit(EV_KEY, KEY_WAKEUP, 0);
		wake_emit(EV_SYN, SYN_REPORT, 0);
	} else {
		run(NULL, 0, (const char *const[]){ "/system/bin/input", "keyevent", "KEYCODE_WAKEUP", NULL });
	}
	logi("input while the screen was off (state %s): woke the screen", v);
}

static void add_dev(const char *name)
{
	if (strncmp(name, "event", 5) != 0 || ndev >= MAXDEV)
		return;
	for (int i = 0; i < ndev; i++)
		if (!strcmp(devs[i].name, name))
			return;
	char path[64];
	snprintf(path, sizeof path, "/dev/input/%s", name);
	int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0)
		return;
	unsigned long keys[KEY_MAX / (8 * sizeof(long)) + 1] = { 0 }, rels[REL_MAX / (8 * sizeof(long)) + 1] = { 0 };
	ioctl(fd, EVIOCGBIT(EV_KEY, sizeof keys), keys);
	ioctl(fd, EVIOCGBIT(EV_REL, sizeof rels), rels);
	char dn[80] = "";
	ioctl(fd, EVIOCGNAME(sizeof dn), dn);
	/* キーボード (拡大/縮小のキーと、画面を点ける)・マウス (ホイールと、画面を点ける)・タッチパッドとタッチスクリーン
	 * (画面を点ける)。電源ボタン・ふた・音量や明るさのキーだけの機器と、自分の「ColorOS x86 wake」は見ない */
	int kbd = test_bit(keys, KEY_LEFTCTRL) || test_bit(keys, KEY_RIGHTCTRL) || test_bit(keys, KEY_SPACE) || test_bit(keys, KEY_A);
	int ptr = test_bit(rels, REL_X) || test_bit(rels, REL_WHEEL) || test_bit(keys, BTN_LEFT) || test_bit(keys, BTN_TOUCH);
	if ((!kbd && !ptr) || !strcmp(dn, WAKE_DEV_NAME)) {
		close(fd);
		return;
	}
	devs[ndev].fd = fd;
	devs[ndev].mods = 0;
	devs[ndev].absmouse = test_bit(keys, BTN_TOOL_MOUSE);
	snprintf(devs[ndev].name, sizeof devs[ndev].name, "%s", name);
	ndev++;
	logi("input %s: %s", name, dn);
}

static unsigned all_mods(void)
{
	unsigned m = 0;
	for (int i = 0; i < ndev; i++)
		m |= devs[i].mods;
	return m;
}

static void zoom(int step)   /* step 0: 100% に戻す */
{
	int cur = pending >= 0 ? pending : current_scale();
	int a = step < 0 ? -step : step, n = 100;
	if (step > 0)
		n = (cur / a + 1) * a;
	else if (step < 0)
		n = ((cur + a - 1) / a - 1) * a;
	pending = clamp_scale(n, g_base, g_w, g_h);
	pending_at = now_ms() + (step ? 400 : 50);
}

/* 0: 続ける、-1: 外れた */
static int on_input(struct dev *d)
{
	struct input_event ev[32];
	for (;;) {
		ssize_t r = read(d->fd, ev, sizeof ev);
		if (r < 0 && errno == EINTR)
			continue;
		if (r < 0 && errno == EAGAIN)
			return 0;
		if (r <= 0)
			return -1;
		for (size_t k = 0; k < (size_t)r / sizeof ev[0]; k++) {
			const struct input_event *e = &ev[k];
			unsigned m;
			if ((e->type == EV_KEY && e->value == 1) || (e->type == EV_REL && e->value) ||
			    (e->type == EV_ABS && d->absmouse))
				wake_on_input();
			if (e->type == EV_KEY) {
				unsigned bit = (e->code == KEY_LEFTCTRL || e->code == KEY_RIGHTCTRL)  ? M_CTRL
					       : (e->code == KEY_LEFTALT || e->code == KEY_RIGHTALT)  ? M_ALT
					       : (e->code == KEY_LEFTMETA || e->code == KEY_RIGHTMETA) ? M_META
												      : 0;
				if (bit) {
					if (e->value)
						d->mods |= bit;
					else
						d->mods &= ~bit;
					continue;
				}
				if (e->value != 1)
					continue;   /* 押したときだけ (押し続けの繰り返しは見ない) */
				m = all_mods();
				if ((m & (M_CTRL | M_ALT)) != (M_CTRL | M_ALT) || (m & M_META))
					continue;
				switch (e->code) {
				case KEY_EQUAL:      /* US 配列の = (+ と同じキー) */
				case KEY_SEMICOLON:  /* 日本語配列の ; (+ と同じキー) */
				case KEY_KPPLUS:
					zoom(10);
					break;
				case KEY_MINUS:
				case KEY_KPMINUS:
					zoom(-10);
					break;
				case KEY_0:
				case KEY_KP0:
					zoom(0);
					break;
				}
			} else if (e->type == EV_REL && e->code == REL_WHEEL && e->value) {
				m = all_mods();
				if ((m & (M_CTRL | M_ALT)) == (M_CTRL | M_ALT) && !(m & M_META))
					zoom(e->value > 0 ? 5 : -5);
			}
		}
	}
}

/* ---------------------------------------------------------------- 常駐: アプリからの指示 */
static int app_uid(void)
{
	FILE *f = fopen("/data/system/packages.list", "re");
	if (!f)
		return -1;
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

static int peer_allowed(int fd)
{
	struct ucred cr;
	socklen_t l = sizeof cr;
	if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cr, &l) < 0)
		return 0;
	int app = (int)(cr.uid % 100000);   /* 利用者ごとの uid から、アプリの番号 */
	if (app == 0 || app == 1000 || app == 2000)   /* root・system・shell (adb) */
		return 1;
	if (app != g_app_uid)
		g_app_uid = app_uid();
	return app == g_app_uid;
}

static void write_all(int fd, const char *s)
{
	size_t n = strlen(s);
	while (n) {
		ssize_t w = write(fd, s, n);
		if (w < 0 && errno == EINTR)
			continue;
		if (w <= 0)
			return;
		s += w;
		n -= (size_t)w;
	}
}

static void handle(int fd)
{
	if (!peer_allowed(fd)) {
		write_all(fd, "error=not allowed\n");
		return;
	}
	struct timeval tv = { 2, 0 };
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
	char req[128];
	size_t n = 0;
	while (n < sizeof req - 1) {
		ssize_t r = read(fd, req + n, sizeof req - 1 - n);
		if (r < 0 && errno == EINTR)
			continue;
		if (r <= 0)
			break;
		n += (size_t)r;
		if (memchr(req, '\n', n))
			break;
	}
	req[n] = 0;
	req[strcspn(req, "\r\n")] = 0;
	char *arg = strchr(req, ' ');
	if (arg) {
		*arg++ = 0;
		while (*arg == ' ')
			arg++;
	}
	const char *err = NULL;
	if (!req[0] || !strcmp(req, "status")) {
	} else if (!strcmp(req, "scale") && arg && *arg) {
		pending = -1;
		if (!strcmp(arg, "+") || !strcmp(arg, "-")) {
			int cur = current_scale();
			apply_scale(arg[0] == '+' ? (cur / 10 + 1) * 10 : ((cur + 9) / 10 - 1) * 10, 0);
		} else if (!strcmp(arg, "reset")) {
			apply_scale(100, 0);
		} else {
			char *e;
			long v = strtol(arg, &e, 10);
			if (e == arg || (*e && strcmp(e, "%")))
				err = "unusable scale";
			else
				apply_scale((int)v, 0);
		}
	} else if (!strcmp(req, "res") && arg && *arg) {
		err = set_res(arg);
	} else if (!strcmp(req, "reboot")) {
		want_reboot = 1;   /* 返事を送ってから再起動する */
	} else {
		err = "unknown command (status / scale <N|+|-|reset> / res <auto|WxH|N%> / reboot)";
	}
	char out[1024];
	status(out, sizeof out);
	write_all(fd, out);
	if (err) {
		write_all(fd, "error=");
		write_all(fd, err);
		write_all(fd, "\n");
	}
}

static socklen_t sock_addr(struct sockaddr_un *a)
{
	memset(a, 0, sizeof *a);
	a->sun_family = AF_UNIX;
	memcpy(a->sun_path + 1, SOCK_NAME, strlen(SOCK_NAME));   /* 先頭の 0 = 抽象名前空間 */
	return (socklen_t)(offsetof(struct sockaddr_un, sun_path) + 1 + strlen(SOCK_NAME));
}

static int cmd_daemon(void)
{
	daemon_mode = 1;
	signal(SIGPIPE, SIG_IGN);
	char v[PROP_VALUE_MAX];
	for (;;) {   /* WindowManager などが動き出すまで待つ */
		prop("sys.boot_completed", v);
		if (!strcmp(v, "1"))
			break;
		sleep(1);
	}
	conf_load(&g_conf);
	screen_get(&g_scr);
	g_boot_density = prop_int("ro.sf.lcd_density", 0);
	struct plan p;
	make_plan(&g_conf, &g_scr, &p);
	g_w = p.w;
	g_h = p.h;
	g_base = p.base;
	reconcile();
	logi("screen %dx%d, drawn at %dx%d, scale %d%% (density %d)", g_scr.w, g_scr.h, g_w, g_h, g_conf.scale, g_last_density);

	struct sockaddr_un a;
	socklen_t al = sock_addr(&a);
	int ls = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (ls < 0 || bind(ls, (struct sockaddr *)&a, al) < 0 || listen(ls, 8) < 0) {
		logi("socket @%s: %s", SOCK_NAME, strerror(errno));
		return 1;
	}
	wake_open();
	int ino = inotify_init1(IN_CLOEXEC | IN_NONBLOCK);
	if (ino >= 0)
		inotify_add_watch(ino, "/dev/input", IN_CREATE);
	DIR *dir = opendir("/dev/input");
	if (dir) {
		struct dirent *de;
		while ((de = readdir(dir)))
			add_dev(de->d_name);
		closedir(dir);
	}
	long long next_check = now_ms() + CHECK_MS;
	for (;;) {
		struct pollfd pf[MAXDEV + 2];
		int n = 0, nd = ndev;
		pf[n++] = (struct pollfd){ ls, POLLIN, 0 };
		pf[n++] = (struct pollfd){ ino, POLLIN, 0 };
		for (int i = 0; i < nd; i++)
			pf[n++] = (struct pollfd){ devs[i].fd, POLLIN, 0 };
		long long now = now_ms(), until = next_check;
		if (pending >= 0 && pending_at < until)
			until = pending_at;
		int r = poll(pf, (nfds_t)n, until > now ? (int)(until - now) : 0);
		if (r < 0 && errno != EINTR) {
			sleep(1);
			continue;
		}
		now = now_ms();
		if (pending >= 0 && now >= pending_at) {
			int s = pending;
			pending = -1;
			apply_scale(s, 1);
			next_check = now + CHECK_MS;
		}
		if (now >= next_check) {
			/* ColorOS の表示サイズなど、ほかの場所で変えた密度を取り込む (次の起動でも同じ割合にする) */
			int d = live_density();
			if (d > 0 && d != g_last_density && pending < 0)
				adopt_density(d, g_base);
			next_check = now_ms() + CHECK_MS;
		}
		if (r <= 0)
			continue;
		if (pf[0].revents & POLLIN) {
			int c = accept4(ls, NULL, NULL, SOCK_CLOEXEC);
			if (c >= 0) {
				handle(c);
				close(c);
				next_check = now_ms() + CHECK_MS;
			}
			if (want_reboot) {
				/* 新しい描画の解像度で起動し直す (Android の通常の終了処理を通す) */
				logi("restarting to use the new drawing size");
				run(NULL, 0, (const char *const[]){ "/system/bin/svc", "power", "reboot", "coloros_x86_display", NULL });
				want_reboot = 0;
			}
		}
		if (pf[1].revents & POLLIN) {
			char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
			ssize_t len = read(ino, buf, sizeof buf);
			for (char *q = buf; len > 0 && q < buf + len;) {
				const struct inotify_event *ie = (const struct inotify_event *)q;
				if (ie->len) {
					usleep(50000);   /* ueventd が作り終えるのを少し待つ */
					add_dev(ie->name);
				}
				q += sizeof *ie + ie->len;
			}
		}
		/* 後ろから見る (外れた機器は最後の機器と入れ替えて消すので、まだ見ていない番号はずれない) */
		for (int i = nd - 1; i >= 0; i--) {
			if (!pf[2 + i].revents)
				continue;
			if (on_input(&devs[i]) < 0) {
				logi("input %s removed", devs[i].name);
				close(devs[i].fd);
				devs[i] = devs[--ndev];
			}
		}
	}
}

/* ---------------------------------------------------------------- 指示を送る (adb shell から) */
static int cmd_client(int argc, char **argv)
{
	char req[160] = "";
	for (int i = 1; i < argc; i++)
		snprintf(req + strlen(req), sizeof req - strlen(req), "%s%s", i > 1 ? " " : "", argv[i]);
	if (!req[0])
		strcpy(req, "status");
	struct sockaddr_un a;
	socklen_t al = sock_addr(&a);
	int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (fd < 0 || connect(fd, (struct sockaddr *)&a, al) < 0) {
		fprintf(stderr, "cxdisplay: the display service (cx_display) is not running\n");
		return 1;
	}
	dprintf(fd, "%s\n", req);
	shutdown(fd, SHUT_WR);
	char buf[2048];
	ssize_t r;
	int bad = 0;
	while ((r = read(fd, buf, sizeof buf - 1)) > 0) {
		buf[r] = 0;
		fputs(buf, stdout);
		if (strstr(buf, "error="))
			bad = 1;
	}
	close(fd);
	return bad;
}

int main(int argc, char **argv)
{
	if (argc >= 2 && !strcmp(argv[1], "boot"))
		return cmd_boot();
	if (argc >= 2 && !strcmp(argv[1], "daemon"))
		return cmd_daemon();
	if (argc >= 2 && (!strcmp(argv[1], "-h") || !strcmp(argv[1], "--help"))) {
		puts("usage: cxdisplay [status] | scale <N|+|-|reset> | res <auto|WxH|N%> | reboot | boot | daemon");
		return 0;
	}
	return cmd_client(argc, argv);
}
