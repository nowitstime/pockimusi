/*
 * pocki-usbd: the device side of the web updater, over the USB serial port
 * (CDC ACM gadget, /dev/ttyGS0, set up by /sbin/pocki-usb serial).
 *
 * Usage: pocki-usbd <data dir>      (the POCKIMUSI partition)
 *
 * Text commands, one per line; every reply line starts OK or ERR. Paths are
 * relative to the data dir: no "..", no leading "/".
 *
 *   HELLO                  OK pockimusi-usb 1 love=<size>:<mtime> battery=<pct>
 *   LIST <dir>             OK, then "F <size> <mtime> <name>" or
 *                          "D 0 <mtime> <name>" lines, then END
 *   GET <path>             OK <size> <crc32>, then <size> raw bytes
 *   PUT <path> <size> <crc32 hex>
 *                          READY, then the host sends <size> raw bytes;
 *                          OK once stored and checked. Stored in
 *                          <data>/.incoming/ until COMMIT.
 *   DEL <path>             OK; the delete happens at COMMIT
 *   COMMIT                 stop the game (it saves on quit, as with the power
 *                          key), move every PUT into place and do every DEL,
 *                          then let pocki-init start the game again. OK <n>
 *   ABORT                  forget pending PUTs and DELs. OK
 *
 * The game is stopped before anything is moved, so its save-on-quit can't
 * overwrite a save that was just restored, and a half-sent file is never
 * loaded. While no cable is in, it sleeps in read().
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define TTY "/dev/ttyGS0"
#define INCOMING ".incoming"
#define MAX_OPS 64
#define MAX_PUT (64L * 1024 * 1024)
#define PAYLOAD_TIMEOUT_MS 10000

static const char *data_dir = "/mnt/POCKIMUSI";
static int fd = -1;

static struct op {
	char path[256];
	int del;
} ops[MAX_OPS];
static int n_ops;

/* ---- CRC-32 (zlib/PNG polynomial, same as the page computes) ------------- */
static uint32_t crc_table[256];

static void crc_init(void)
{
	uint32_t c;
	int n, k;
	for (n = 0; n < 256; n++) {
		c = (uint32_t)n;
		for (k = 0; k < 8; k++)
			c = (c & 1) ? 0xEDB88320u ^ (c >> 1) : c >> 1;
		crc_table[n] = c;
	}
}

static uint32_t crc_update(uint32_t crc, const unsigned char *buf, size_t len)
{
	crc = ~crc;
	while (len--)
		crc = crc_table[(crc ^ *buf++) & 0xff] ^ (crc >> 8);
	return ~crc;
}

/* ---- serial I/O ------------------------------------------------------------ */
static int64_t monotonic_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int write_all(const void *buf, size_t len)
{
	const char *p = buf;
	int64_t deadline = monotonic_ms() + 15000;
	while (len) {
		ssize_t w = write(fd, p, len);
		if (w < 0) {
			if (errno == EINTR || errno == EAGAIN) {
				int64_t rem = deadline - monotonic_ms();
				struct pollfd pf = { fd, POLLOUT, 0 };
				int pr;
				if (rem <= 0)
					return -1;
				pr = poll(&pf, 1, rem > 1000 ? 1000 : (int)rem);
				if (pr < 0 && errno != EINTR)
					return -1;
				if (pr > 0 && (pf.revents & (POLLHUP | POLLERR | POLLNVAL)))
					return -1;
				continue;
			}
			return -1;
		}
		if (w == 0)
			return -1;
		p += w;
		len -= (size_t)w;
		deadline = monotonic_ms() + 15000;
	}
	return 0;
}

static void reply(const char *fmt, ...)
{
	char buf[512];
	va_list ap;
	int n;
	va_start(ap, fmt);
	n = vsnprintf(buf, sizeof(buf) - 1, fmt, ap);
	va_end(ap);
	if (n < 0)
		return;
	if (n > (int)sizeof(buf) - 2)
		n = sizeof(buf) - 2;
	buf[n++] = '\n';
	write_all(buf, (size_t)n);
}

static unsigned char rbuf[4096];
static size_t rpos, rlen;

/* Write all bytes to a regular file fd, handling partial writes and EINTR. */
static int write_file_all(int f, const unsigned char *buf, size_t len)
{
	while (len) {
		ssize_t w = write(f, buf, len);
		if (w < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (w == 0)
			return -1;
		buf += w;
		len -= (size_t)w;
	}
	return 0;
}

/* -1 on error/hang-up, 0 on genuine timeout, else bytes read (>0) */
static ssize_t fill(int timeout_ms)
{
	int64_t deadline = timeout_ms >= 0 ? monotonic_ms() + timeout_ms : -1;
	for (;;) {
		int wait_ms = -1;
		struct pollfd pf = { fd, POLLIN, 0 };
		ssize_t r;
		int p;
		if (deadline >= 0) {
			int64_t rem = deadline - monotonic_ms();
			if (rem <= 0)
				return 0;
			wait_ms = rem > 60000 ? 60000 : (int)rem;
		}
		p = poll(&pf, 1, wait_ms);
		if (p == 0) {
			if (deadline >= 0 && monotonic_ms() < deadline)
				continue;
			return 0;
		}
		if (p < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if ((pf.revents & (POLLHUP | POLLERR)) && !(pf.revents & POLLIN))
			return -1;
		r = read(fd, rbuf, sizeof(rbuf));
		if (r < 0) {
			if (errno == EINTR || errno == EAGAIN)
				continue;
			return -1;
		}
		if (r == 0)
			return -1;
		rpos = 0;
		rlen = (size_t)r;
		return r;
	}
}

/* a line without the newline; -1 when the port went away */
static int read_line(char *out, size_t len)
{
	size_t n = 0;
	for (;;) {
		if (rpos == rlen) {
			ssize_t r = fill(-1);
			if (r < 0)
				return -1;
			if (r == 0)
				continue;
		}
		while (rpos < rlen) {
			char c = (char)rbuf[rpos++];
			if (c == '\n') {
				if (n && out[n - 1] == '\r')
					n--;
				out[n] = 0;
				return (int)n;
			}
			if (n < len - 1)
				out[n++] = c;
		}
	}
}

/* ---- paths ----------------------------------------------------------------- */
static int safe_path(const char *p)
{
	const char *s, *seg;
	if (!*p || *p == '/' || strlen(p) > 200)
		return 0;
	seg = p;
	for (s = p; ; s++) {
		unsigned char ch = (unsigned char)*s;
		if (ch == '/' || ch == '\0') {
			size_t slen = (size_t)(s - seg);
			if (slen == 0)
				return 0;
			if ((slen == 1 && seg[0] == '.') ||
			    (slen == 2 && seg[0] == '.' && seg[1] == '.'))
				return 0;
			if (seg == p && slen == sizeof(INCOMING) - 1 &&
			    memcmp(seg, INCOMING, slen) == 0)
				return 0;
			if (ch == '\0')
				break;
			seg = s + 1;
			continue;
		}
		if (ch <= 0x20 || ch == 0x7f || ch == '\\' || ch == '\'' || ch == ':' ||
		    ch == '*' || ch == '?' || ch == '"' || ch == '<' || ch == '>' || ch == '|')
			return 0;
	}
	return 1;
}

static void mkdirs_for(const char *file)
{
	char tmp[600], *s;
	snprintf(tmp, sizeof(tmp), "%s", file);
	for (s = tmp + 1; *s; s++)
		if (*s == '/') {
			*s = 0;
			mkdir(tmp, 0755);
			*s = '/';
		}
}

static void full(char *out, size_t len, const char *rel)
{
	snprintf(out, len, "%s/%s", data_dir, rel);
}

static void incoming(char *out, size_t len, const char *rel)
{
	snprintf(out, len, "%s/%s/%s", data_dir, INCOMING, rel);
}

/* ---- commands -------------------------------------------------------------- */
static void cmd_hello(void)
{
	char path[512], bat[16] = "?";
	struct stat st;
	FILE *f = fopen("/sys/class/power_supply/battery/capacity", "r");
	if (f) {
		if (fgets(bat, sizeof(bat), f))
			bat[strcspn(bat, "\r\n")] = 0;
		fclose(f);
	}
	full(path, sizeof(path), "Pockimusi.love");
	if (stat(path, &st) == 0)
		reply("OK pockimusi-usb 1 love=%lld:%lld battery=%s", (long long)st.st_size,
		      (long long)st.st_mtime, bat);
	else
		reply("OK pockimusi-usb 1 love=builtin battery=%s", bat);
}

static void cmd_list(const char *rel)
{
	char dir[512], path[800];
	DIR *d;
	struct dirent *e;
	struct stat st;
	int is_logs = (strcmp(rel, "logs") == 0);
	if (!*rel || strcmp(rel, ".") == 0)
		snprintf(dir, sizeof(dir), "%s", data_dir);
	else if (!safe_path(rel)) {
		reply("ERR bad path");
		return;
	} else
		full(dir, sizeof(dir), rel);
	d = opendir(dir);
	if (!d && !is_logs) {
		reply("ERR %s", strerror(errno));
		return;
	}
	reply("OK");
	/* Live logs live in tmpfs (/run/logs) during play to avoid SD card wear;
	 * list them first and skip duplicates when reading persisted $DATA/logs. */
	if (is_logs) {
		DIR *rd = opendir("/run/logs");
		if (rd) {
			while ((e = readdir(rd))) {
				if (e->d_name[0] == '.')
					continue;
				snprintf(path, sizeof(path), "/run/logs/%s", e->d_name);
				if (stat(path, &st) != 0)
					continue;
				reply("%c %lld %lld %s", S_ISDIR(st.st_mode) ? 'D' : 'F',
				      S_ISDIR(st.st_mode) ? 0LL : (long long)st.st_size,
				      (long long)st.st_mtime, e->d_name);
			}
			closedir(rd);
		}
	}
	if (d) {
		while ((e = readdir(d))) {
			if (e->d_name[0] == '.')
				continue;
			if (is_logs) {
				snprintf(path, sizeof(path), "/run/logs/%s", e->d_name);
				if (access(path, F_OK) == 0)
					continue;
			}
			snprintf(path, sizeof(path), "%s/%s", dir, e->d_name);
			if (stat(path, &st) != 0)
				continue;
			reply("%c %lld %lld %s", S_ISDIR(st.st_mode) ? 'D' : 'F',
			      S_ISDIR(st.st_mode) ? 0LL : (long long)st.st_size, (long long)st.st_mtime,
			      e->d_name);
		}
		closedir(d);
	}
	reply("END");
}

static void cmd_get(const char *rel)
{
	char path[512];
	unsigned char buf[16384];
	uint32_t crc = 0;
	struct stat st;
	long long size, rem, hashed = 0;
	ssize_t r;
	int f = -1;
	if (!safe_path(rel)) {
		reply("ERR bad path");
		return;
	}
	/* Prefer live tmpfs log when the updater reads logs/<name> */
	if (strncmp(rel, "logs/", 5) == 0 && strchr(rel + 5, '/') == NULL) {
		snprintf(path, sizeof(path), "/run/logs/%s", rel + 5);
		f = open(path, O_RDONLY | O_CLOEXEC);
	}
	if (f < 0) {
		full(path, sizeof(path), rel);
		f = open(path, O_RDONLY | O_CLOEXEC);
	}
	if (f < 0 || fstat(f, &st) != 0 || !S_ISREG(st.st_mode)) {
		reply("ERR %s", f < 0 ? strerror(errno) : "not a file");
		if (f >= 0)
			close(f);
		return;
	}
	/* Cap both passes to a single snapshotted size so live growing files
	 * (e.g. logs/pockimusi.txt) never emit trailing bytes past <size> and
	 * desync Web Serial framing. */
	size = st.st_size > 0 ? (long long)st.st_size : 0;
	rem = size;
	while (rem > 0) {
		size_t want = rem < (long long)sizeof(buf) ? (size_t)rem : sizeof(buf);
		r = read(f, buf, want);
		if (r < 0) {
			if (errno == EINTR)
				continue;
			reply("ERR %s", strerror(errno));
			close(f);
			return;
		}
		if (r == 0)
			break;
		crc = crc_update(crc, buf, (size_t)r);
		hashed += r;
		rem -= r;
	}
	size = hashed;
	if (lseek(f, 0, SEEK_SET) < 0) {
		reply("ERR %s", strerror(errno));
		close(f);
		return;
	}
	reply("OK %lld %08x", size, crc);
	rem = size;
	while (rem > 0) {
		size_t want = rem < (long long)sizeof(buf) ? (size_t)rem : sizeof(buf);
		r = read(f, buf, want);
		if (r < 0) {
			if (errno == EINTR)
				continue;
			r = 0;
		}
		if (r == 0) {
			/* File shrank between pass 1 and pass 2: pad to <size> so
			 * binary framing stays aligned and client CRC check catches it. */
			memset(buf, 0, want);
			if (write_all(buf, want) < 0)
				break;
			rem -= (long long)want;
			continue;
		}
		if (write_all(buf, (size_t)r) < 0)
			break;
		rem -= r;
	}
	close(f);
}

static void cmd_put(const char *args)
{
	char rel[256], path[512], tmp[540];
	long long size, left;
	unsigned want, crc = 0;
	int f, i, ok = 1;
	if (sscanf(args, "%255s %lld %x", rel, &size, &want) != 3 || size < 0 || size > MAX_PUT) {
		reply("ERR usage: PUT <path> <size> <crc32>");
		return;
	}
	if (!safe_path(rel)) {
		reply("ERR bad path");
		return;
	}
	for (i = 0; i < n_ops; i++)
		if (strcmp(ops[i].path, rel) == 0)
			break;
	if (i == MAX_OPS) {
		reply("ERR too many pending files, COMMIT first");
		return;
	}
	incoming(path, sizeof(path), rel);
	snprintf(tmp, sizeof(tmp), "%s.part", path);
	mkdirs_for(tmp);
	f = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (f < 0) {
		reply("ERR %s", strerror(errno));
		return;
	}
	reply("READY");
	for (left = size; left > 0;) {
		size_t take;
		if (rpos == rlen) {
			ssize_t r = fill(PAYLOAD_TIMEOUT_MS);
			if (r <= 0) {
				ok = 0;
				break;
			}
		}
		take = rlen - rpos < (size_t)left ? rlen - rpos : (size_t)left;
		crc = crc_update(crc, rbuf + rpos, take);
		if (ok == 1 && write_file_all(f, rbuf + rpos, take) != 0)
			ok = -1;
		rpos += take;
		left -= (long long)take;
	}
	if (ok == 1 && fsync(f) != 0)
		ok = -1;
	close(f);
	if (left > 0) {
		unlink(tmp);
		reply("ERR transfer stopped after %lld of %lld bytes", size - left, size);
		return;
	}
	if (ok != 1) {
		unlink(tmp);
		reply("ERR could not write to the card");
		return;
	}
	if (crc != want) {
		unlink(tmp);
		reply("ERR checksum mismatch (got %08x)", crc);
		return;
	}
	if (rename(tmp, path) != 0) {
		unlink(tmp);
		reply("ERR %s", strerror(errno));
		return;
	}
	for (i = 0; i < n_ops; i++)
		if (strcmp(ops[i].path, rel) == 0)
			break;
	snprintf(ops[i].path, sizeof(ops[i].path), "%s", rel);
	ops[i].del = 0;
	if (i == n_ops)
		n_ops++;
	reply("OK");
}

static void cmd_del(const char *rel)
{
	int i;
	if (!safe_path(rel)) {
		reply("ERR bad path");
		return;
	}
	for (i = 0; i < n_ops; i++)
		if (strcmp(ops[i].path, rel) == 0)
			break;
	if (i == MAX_OPS) {
		reply("ERR too many pending changes, COMMIT first");
		return;
	}
	snprintf(ops[i].path, sizeof(ops[i].path), "%s", rel);
	ops[i].del = 1;
	if (i == n_ops)
		n_ops++;
	reply("OK");
}

static pid_t find_love(void)
{
	DIR *d = opendir("/proc");
	struct dirent *e;
	pid_t found = 0;
	if (!d)
		return 0;
	while ((e = readdir(d)) && !found) {
		char path[64], comm[32] = "";
		pid_t pid = atoi(e->d_name);
		FILE *f;
		if (pid <= 1)
			continue;
		snprintf(path, sizeof(path), "/proc/%d/comm", pid);
		f = fopen(path, "r");
		if (!f)
			continue;
		if (fgets(comm, sizeof(comm), f))
			comm[strcspn(comm, "\n")] = 0;
		fclose(f);
		if (strcmp(comm, "love") == 0)
			found = pid;
	}
	closedir(d);
	return found;
}

static void touch(const char *path)
{
	int f = open(path, O_WRONLY | O_CREAT | O_CLOEXEC, 0644);
	if (f >= 0)
		close(f);
}

static void clear_incoming(void)
{
	char cmd[600];
	snprintf(cmd, sizeof(cmd), "rm -rf '%s/%s'", data_dir, INCOMING);
	if (system(cmd) != 0)
		fprintf(stderr, "pocki-usbd: could not clear %s\n", INCOMING);
	n_ops = 0;
}

static void cmd_commit(void)
{
	char src[512], dst[512];
	pid_t love;
	int i, done = 0, failed = 0;

	/* pocki-init: relaunch instead of powering off, and wait for /run/pocki-hold */
	touch("/run/pocki-hold");
	touch("/run/pocki-restart");
	love = find_love();
	if (love > 0) {
		kill(love, SIGTERM); /* Pockimusi saves on quit */
		for (i = 0; i < 100 && kill(love, 0) == 0; i++)
			usleep(100000);
		if (kill(love, 0) == 0)
			kill(love, SIGKILL);
	} else {
		unlink("/run/pocki-restart"); /* no game to restart */
	}
	for (i = 0; i < n_ops; i++) {
		full(dst, sizeof(dst), ops[i].path);
		if (ops[i].del) {
			char cmd[600];
			snprintf(cmd, sizeof(cmd), "rm -rf '%s'", dst);
			if (system(cmd) == 0)
				done++;
			else
				failed++;
			continue;
		}
		incoming(src, sizeof(src), ops[i].path);
		mkdirs_for(dst);
		if (rename(src, dst) == 0)
			done++;
		else
			failed++;
	}
	clear_incoming();
	sync();
	unlink("/run/pocki-hold");
	if (failed)
		reply("ERR %d changes failed (%d done)", failed, done);
	else
		reply("OK %d", done);
}

static int open_port(void)
{
	struct termios t;
	const char *tty = getenv("POCKI_USBD_TTY");   /* for tests */
	int f = open(tty ? tty : TTY, O_RDWR | O_NOCTTY | O_CLOEXEC);
	if (f < 0)
		return -1;
	if (tcgetattr(f, &t) == 0) {
		cfmakeraw(&t);
		t.c_cc[VMIN] = 1;
		t.c_cc[VTIME] = 0;
		tcsetattr(f, TCSANOW, &t);
	}
	return f;
}

int main(int argc, char **argv)
{
	char line[600];
	if (argc > 1)
		data_dir = argv[1];
	signal(SIGPIPE, SIG_IGN);
	signal(SIGCHLD, SIG_DFL);
	crc_init();
	clear_incoming();
	for (;;) {
		fd = open_port();
		if (fd < 0) {
			sleep(1);
			continue;
		}
		rpos = rlen = 0;
		clear_incoming();
		while (read_line(line, sizeof(line)) >= 0) {
			char *arg = strchr(line, ' ');
			if (arg)
				*arg++ = 0;
			else
				arg = line + strlen(line);
			if (!*line)
				continue;
			if (!strcmp(line, "HELLO"))
				cmd_hello();
			else if (!strcmp(line, "LIST"))
				cmd_list(arg);
			else if (!strcmp(line, "GET"))
				cmd_get(arg);
			else if (!strcmp(line, "PUT"))
				cmd_put(arg);
			else if (!strcmp(line, "DEL"))
				cmd_del(arg);
			else if (!strcmp(line, "COMMIT"))
				cmd_commit();
			else if (!strcmp(line, "ABORT")) {
				clear_incoming();
				reply("OK");
			} else
				reply("ERR unknown command %s", line);
		}
		close(fd);
		fd = -1;
		clear_incoming();
		sleep(1);
	}
	return 0;
}
