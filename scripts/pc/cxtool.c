/*
 * cxtool: ColorOS x86 の PC 用の小さな道具 (静的リンク。インストーラーと Android の両方で使う)
 *
 *   cxtool unsparse <出力> <入力> [<入力>...]
 *       Android の sparse イメージ (分割したものはつなげて読む) を、ディスクのパーティションやファイルに書き戻す。
 *       sparse でないイメージはそのまま写す。進み具合を標準エラーに % で出す
 *   cxtool bootconfig <設定の文字列ファイル> <出力>
 *       Linux の bootconfig (initrd の後ろに付ける起動設定) を作る。GRUB で initrd の最後に読ませる
 *   cxtool vt [<tty>]
 *       文字の画面 (VT) をグラフィックスの状態にし、キーボードの入力を受けないようにする。
 *       Android の画面の上に文字が出たり、打った文字が裏の文字の画面に溜まったりしないように (既定 /dev/tty0)
 *
 * ビルド: gcc -O2 -static -Wall -Wextra -o cxtool cxtool.c
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/kd.h>
#include <linux/vt.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

static void die(const char *what)
{
	fprintf(stderr, "cxtool: %s: %s\n", what, strerror(errno));
	exit(1);
}

/* ---------------------------------------------------------------- 分割された入力をひと続きに読む */
static char **in_files;
static int in_count, in_index = -1, in_fd = -1;

static int next_input(void)
{
	if (in_fd >= 0)
		close(in_fd);
	in_fd = -1;
	if (++in_index >= in_count)
		return 0;
	in_fd = open(in_files[in_index], O_RDONLY);
	if (in_fd < 0)
		die(in_files[in_index]);
	return 1;
}

/* n バイト読む。入力の終わりなら 0、途中で終わったら異常終了 */
static int read_full(void *buf, size_t n)
{
	size_t done = 0;
	while (done < n) {
		if (in_fd < 0 && !next_input())
			break;
		ssize_t r = read(in_fd, (char *)buf + done, n - done);
		if (r < 0)
			die("read");
		if (r == 0) {
			if (!next_input())
				break;
			continue;
		}
		done += (size_t)r;
	}
	if (done == 0)
		return 0;
	if (done != n) {
		fprintf(stderr, "cxtool: input ended early\n");
		exit(1);
	}
	return 1;
}

static void write_full(int fd, const void *buf, size_t n)
{
	size_t done = 0;
	while (done < n) {
		ssize_t w = write(fd, (const char *)buf + done, n - done);
		if (w < 0)
			die("write");
		done += (size_t)w;
	}
}

static void progress(uint64_t done, uint64_t total)
{
	static int last = -1;
	int pct = total ? (int)(done * 100 / total) : 100;
	if (pct != last) {
		fprintf(stderr, "\r  %3d%%", pct);
		last = pct;
	}
}

/* ---------------------------------------------------------------- unsparse */
struct sparse_header {
	uint32_t magic;
	uint16_t major_version, minor_version, file_hdr_sz, chunk_hdr_sz;
	uint32_t blk_sz, total_blks, total_chunks, image_checksum;
} __attribute__((packed));

struct chunk_header {
	uint16_t chunk_type, reserved1;
	uint32_t chunk_sz, total_sz;
} __attribute__((packed));

#define SPARSE_MAGIC 0xed26ff3a
#define CHUNK_RAW 0xCAC1
#define CHUNK_FILL 0xCAC2
#define CHUNK_DONT_CARE 0xCAC3
#define CHUNK_CRC32 0xCAC4
#define BUF_SIZE (4 << 20)

static int cmd_unsparse(int argc, char **argv)
{
	if (argc < 4) {
		fprintf(stderr, "usage: cxtool unsparse <out> <in> [<in>...]\n");
		return 2;
	}
	int out = open(argv[2], O_WRONLY | O_CREAT, 0644);
	if (out < 0)
		die(argv[2]);
	in_files = argv + 3;
	in_count = argc - 3;
	uint64_t total = 0;
	for (int i = 0; i < in_count; i++) {
		struct stat st;
		if (stat(in_files[i], &st) < 0)
			die(in_files[i]);
		total += (uint64_t)st.st_size;
	}
	char *buf = malloc(BUF_SIZE);
	if (!buf)
		die("malloc");

	struct sparse_header sh;
	if (!read_full(&sh, sizeof(sh))) {
		fprintf(stderr, "cxtool: empty input\n");
		return 1;
	}
	uint64_t consumed = sizeof(sh);
	if (sh.magic != SPARSE_MAGIC) {
		/* sparse でない: そのまま写す */
		write_full(out, &sh, sizeof(sh));
		for (;;) {
			size_t n = 0;
			while (n < BUF_SIZE) {
				if (in_fd < 0 && !next_input())
					break;
				ssize_t r = read(in_fd, buf + n, BUF_SIZE - n);
				if (r < 0)
					die("read");
				if (r == 0) {
					if (!next_input())
						break;
					continue;
				}
				n += (size_t)r;
			}
			if (!n)
				break;
			write_full(out, buf, n);
			consumed += n;
			progress(consumed, total);
		}
	} else {
		if (sh.file_hdr_sz > sizeof(sh)) {
			size_t skip = sh.file_hdr_sz - sizeof(sh);
			read_full(buf, skip);
			consumed += skip;
		}
		uint64_t pos = 0;
		for (uint32_t c = 0; c < sh.total_chunks; c++) {
			struct chunk_header ch;
			if (!read_full(&ch, sizeof(ch))) {
				fprintf(stderr, "cxtool: missing chunk %u\n", c);
				return 1;
			}
			if (sh.chunk_hdr_sz > sizeof(ch))
				read_full(buf, sh.chunk_hdr_sz - sizeof(ch));
			consumed += sh.chunk_hdr_sz;
			uint64_t len = (uint64_t)ch.chunk_sz * sh.blk_sz;
			uint32_t data = ch.total_sz - sh.chunk_hdr_sz;
			switch (ch.chunk_type) {
			case CHUNK_RAW:
				if (lseek(out, (off_t)pos, SEEK_SET) < 0)
					die("seek");
				for (uint64_t left = len; left;) {
					size_t n = left < BUF_SIZE ? (size_t)left : BUF_SIZE;
					read_full(buf, n);
					write_full(out, buf, n);
					left -= n;
					consumed += n;
					progress(consumed, total);
				}
				break;
			case CHUNK_FILL: {
				uint32_t v;
				read_full(&v, sizeof(v));
				consumed += sizeof(v);
				for (size_t i = 0; i < BUF_SIZE / 4; i++)
					((uint32_t *)buf)[i] = v;
				if (lseek(out, (off_t)pos, SEEK_SET) < 0)
					die("seek");
				for (uint64_t left = len; left;) {
					size_t n = left < BUF_SIZE ? (size_t)left : BUF_SIZE;
					write_full(out, buf, n);
					left -= n;
				}
				break;
			}
			case CHUNK_DONT_CARE:
				break; /* 使われない場所。書かずに飛ばす */
			case CHUNK_CRC32:
				read_full(buf, data);
				consumed += data;
				len = 0;
				break;
			default:
				fprintf(stderr, "cxtool: unknown chunk type 0x%x\n", ch.chunk_type);
				return 1;
			}
			pos += len;
		}
		/* ファイルに書いたときは大きさをそろえる (ブロックデバイスでは何もしない) */
		struct stat st;
		if (fstat(out, &st) == 0 && S_ISREG(st.st_mode) && (uint64_t)st.st_size < pos)
			if (ftruncate(out, (off_t)pos) < 0)
				die("truncate");
	}
	progress(total, total);
	fprintf(stderr, "\n");
	if (fsync(out) < 0 && errno != EINVAL)
		die("fsync");
	close(out);
	return 0;
}

/* ---------------------------------------------------------------- bootconfig */
static int cmd_bootconfig(int argc, char **argv)
{
	if (argc != 4) {
		fprintf(stderr, "usage: cxtool bootconfig <text> <out>\n");
		return 2;
	}
	int fd = open(argv[2], O_RDONLY);
	if (fd < 0)
		die(argv[2]);
	struct stat st;
	if (fstat(fd, &st) < 0)
		die("stat");
	size_t len = (size_t)st.st_size;
	size_t size = len + 1;               /* 終わりの NUL を含む */
	size_t pad = (4 - size % 4) % 4;
	char *data = calloc(size + pad + 20, 1);
	if (!data)
		die("calloc");
	size_t done = 0;
	while (done < len) {
		ssize_t r = read(fd, data + done, len - done);
		if (r <= 0)
			die("read");
		done += (size_t)r;
	}
	close(fd);
	uint32_t csum = 0;
	for (size_t i = 0; i < size; i++)
		csum += (unsigned char)data[i];
	size += pad;
	uint32_t le_size = (uint32_t)size, le_csum = csum;   /* x86 はリトルエンディアン */
	memcpy(data + size, &le_size, 4);
	memcpy(data + size + 4, &le_csum, 4);
	memcpy(data + size + 8, "#BOOTCONFIG\n", 12);
	int out = open(argv[3], O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (out < 0)
		die(argv[3]);
	write_full(out, data, size + 20);
	close(out);
	return 0;
}

/* ---------------------------------------------------------------- vt */
static int cmd_vt(int argc, char **argv)
{
	const char *tty = argc > 2 ? argv[2] : "/dev/tty0";
	int fd = -1;
	for (int i = 0; i < 50 && fd < 0; i++) {   /* ueventd が作るまで最大 5 秒待つ */
		fd = open(tty, O_RDWR | O_NOCTTY);
		if (fd < 0)
			usleep(100000);
	}
	if (fd < 0)
		die(tty);
	if (ioctl(fd, KDSETMODE, KD_GRAPHICS) < 0)
		perror("cxtool: KDSETMODE");
	if (ioctl(fd, KDSKBMODE, K_OFF) < 0)
		perror("cxtool: KDSKBMODE");
	close(fd);
	return 0;
}

int main(int argc, char **argv)
{
	if (argc >= 2 && !strcmp(argv[1], "unsparse"))
		return cmd_unsparse(argc, argv);
	if (argc >= 2 && !strcmp(argv[1], "bootconfig"))
		return cmd_bootconfig(argc, argv);
	if (argc >= 2 && !strcmp(argv[1], "vt"))
		return cmd_vt(argc, argv);
	fprintf(stderr, "usage: cxtool unsparse|bootconfig|vt ...\n");
	return 2;
}
