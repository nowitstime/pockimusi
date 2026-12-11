/*
 * pocki-usbd: the device side of the web updater, over the USB serial port
 * (CDC ACM gadget, /dev/ttyGS0, set up by /sbin/pocki-usb serial).
 *
 * Usage: pocki-usbd <data dir>      (the POCKIMUSI partition)
 *
 * Text commands, one per line; every reply line starts OK or ERR. Paths are
 * relative to the data dir: no ".", no "..", no leading/trailing "/", no "//",
 * and no ".incoming".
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
 * loaded. While no cable is in, it waits in poll().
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
static volatile sig_atomic_t stop_requested = 0;

static struct op {
	char path[256];
	int del;
} ops[MAX_OPS];
static int n_ops;

static unsigned char rbuf[65536];
static size_t rpos, rlen;
static unsigned char getbuf[65536];

static void on_stop_signal(int sig)
{
	(void)sig;
	stop_requested = 1;
}

static long long now_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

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

/* ---- serial & file I/O ----------------------------------------------------- */
static int write_all(const void *buf, size_t len)
{
	const char *p = buf;
	long long deadline = now_ms() + PAYLOAD_TIMEOUT_MS;

	while (len > 0) {
		ssize_t w = write(fd, p, len);
		if (w < 0) {
			if (errno == EINTR || errno == EAGAIN) {
				long long rem;
				struct pollfd pf;
				int pr;
				if (errno == EINTR && stop_requested)
					return -1;
				rem = deadline - now_ms();
				if (rem <= 0)
					return -1;
				pf.fd = fd;
				pf.events = POLLOUT;
				pf.revents = 0;
				pr = poll(&pf, 1, (int)rem);
				if (pr <= 0 ||
				    (pf.revents & (POLLHUP | POLLERR | POLLNVAL)) ||
				    !(pf.revents & POLLOUT))
					return -1;
				continue;
			}
			return -1;
		}
		if (w == 0)
			return -1;
		p += (size_t)w;
		len -= (size_t)w;
	}
	return 0;
}

static int write_file_all(int f, const unsigned char *buf, size_t len)
{
	while (len > 0) {
		ssize_t w = write(f, buf, len);
		if (w < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (w == 0)
			return -1;
		buf += (size_t)w;
		len -= (size_t)w;
	}
	return 0;
}

static int reply(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

static int reply(const char *fmt, ...)
{
	char buf[512];
	va_list ap;
	int n;
	va_start(ap, fmt);
	n = vsnprintf(buf, sizeof(buf) - 1, fmt, ap);
	va_end(ap);
	if (n < 0)
		return -1;
	if (n > (int)sizeof(buf) - 2)
		n = (int)sizeof(buf) - 2;
	buf[n++] = '\n';
	return write_all(buf, (size_t)n);
}

/* -1 on error/hang-up/stop, 0 on timeout, else bytes */
static ssize_t fill(int timeout_ms)
{
	long long deadline = timeout_ms > 0 ? now_ms() + timeout_ms : -1;

	for (;;) {
		struct pollfd pf;
		int wait_ms, p;
		ssize_t r;

		if (stop_requested)
			return -1;
		if (timeout_ms < 0) {
			wait_ms = -1;
		} else if (timeout_ms == 0) {
			wait_ms = 0;
		} else {
			long long rem = deadline - now_ms();
			if (rem <= 0)
				return 0;
			wait_ms = (int)rem;
		}

		pf.fd = fd;
		pf.events = POLLIN;
		pf.revents = 0;
		p = poll(&pf, 1, wait_ms);
		if (p == 0)
			return 0;
		if (p < 0) {
			if (errno == EINTR && !stop_requested)
				continue;
			return -1;
		}
		if ((pf.revents & (POLLHUP | POLLERR | POLLNVAL)) && !(pf.revents & POLLIN))
			return -1;
		r = read(fd, rbuf, sizeof(rbuf));
		if (r > 0) {
			rpos = 0;
			rlen = (size_t)r;
			return r;
		}
		if (r == 0)
			return -1;
		if (errno == EINTR && !stop_requested)
			continue;
		if (errno == EAGAIN) {
			if (pf.revents & (POLLHUP | POLLERR | POLLNVAL))
				return -1;
			if (timeout_ms == 0)
				return 0;
			continue;
		}
		return -1;
	}
}

/* a line without the newline; -1 when the port went away or stop requested */
static int read_line(char *out, size_t len)
{
	size_t n = 0;
	for (;;) {
		if (stop_requested)
			return -1;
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

/* ---- paths & filesystem ---------------------------------------------------- */
static int safe_path(const char *p)
{
	size_t len;
	const char *s, *seg;
	int first = 1;

	if (!p || !*p)
		return 0;
	len = strlen(p);
	if (len > 200 || p[0] == '/' || p[len - 1] == '/')
		return 0;
	for (s = p; *s; s++) {
		unsigned char c = (unsigned char)*s;
		if (c < 0x20 || c == 0x7f || c == '\\' || c == '\'' || c == ':' ||
		    c == '*' || c == '?' || c == '"' || c == '<' || c == '>' || c == '|')
			return 0;
	}
	seg = p;
	for (s = p; ; s++) {
		if (*s == '/' || *s == '\0') {
			size_t slen = (size_t)(s - seg);
			if (slen == 0)
				return 0;
			if ((slen == 1 && seg[0] == '.') ||
			    (slen == 2 && seg[0] == '.' && seg[1] == '.'))
				return 0;
			if (first && slen == sizeof(INCOMING) - 1 &&
			    memcmp(seg, INCOMING, slen) == 0)
				return 0;
			first = 0;
			if (*s == '\0')
				break;
			seg = s + 1;
		}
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

static int remove_tree(const char *path)
{
	struct stat st;
	DIR *d;
	struct dirent *e;
	size_t plen;
	int ret = 0;

	if (lstat(path, &st) != 0)
		return errno == ENOENT ? 0 : -1;
	if (!S_ISDIR(st.st_mode))
		return (unlink(path) == 0 || errno == ENOENT) ? 0 : -1;

	d = opendir(path);
	if (!d)
		return errno == ENOENT ? 0 : -1;

	plen = strlen(path);
	while ((e = readdir(d)) != NULL) {
		size_t nlen;
		char *child;
		if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0)
			continue;
		nlen = strlen(e->d_name);
		child = malloc(plen + 1 + nlen + 1);
		if (!child) {
			ret = -1;
			continue;
		}
		memcpy(child, path, plen);
		child[plen] = '/';
		memcpy(child + plen + 1, e->d_name, nlen + 1);
		if (remove_tree(child) != 0)
			ret = -1;
		free(child);
	}
	closedir(d);
	if (rmdir(path) != 0 && errno != ENOENT)
		ret = -1;
	return ret;
}

/* ---- commands -------------------------------------------------------------- */
static int cmd_hello(void)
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
		return reply("OK pockimusi-usb 1 love=%lld:%lld battery=%s",
			     (long long)st.st_size, (long long)st.st_mtime, bat);
	return reply("OK pockimusi-usb 1 love=builtin battery=%s", bat);
}

static int cmd_list(const char *rel)
{
	char dir[512], path[800];
	DIR *d;
	struct dirent *e;
	struct stat st;
	if (!*rel || strcmp(rel, ".") == 0)
		snprintf(dir, sizeof(dir), "%s", data_dir);
	else if (!safe_path(rel))
		return reply("ERR bad path");
	else
		full(dir, sizeof(dir), rel);
	d = opendir(dir);
	if (!d)
		return reply("ERR %s", strerror(errno));
	if (reply("OK") < 0) {
		closedir(d);
		return -1;
	}
	while ((e = readdir(d))) {
		if (e->d_name[0] == '.')
			continue;
		snprintf(path, sizeof(path), "%s/%s", dir, e->d_name);
		if (stat(path, &st) != 0)
			continue;
		if (reply("%c %lld %lld %s", S_ISDIR(st.st_mode) ? 'D' : 'F',
			  S_ISDIR(st.st_mode) ? 0LL : (long long)st.st_size,
			  (long long)st.st_mtime, e->d_name) < 0) {
			closedir(d);
			return -1;
		}
	}
	closedir(d);
	return reply("END");
}

static int cmd_get(const char *rel)
{
	char path[512];
	uint32_t crc = 0;
	struct stat st;
	long long total = 0, left;
	ssize_t r;
	int f;

	if (!safe_path(rel))
		return reply("ERR bad path");
	full(path, sizeof(path), rel);
	f = open(path, O_RDONLY | O_CLOEXEC);
	if (f < 0 || fstat(f, &st) != 0 || !S_ISREG(st.st_mode)) {
		int err = errno;
		if (f >= 0)
			close(f);
		return reply("ERR %s", f < 0 ? strerror(err) : "not a file");
	}

	/* Pass 1: count exact bytes read and compute CRC-32 */
	for (;;) {
		r = read(f, getbuf, sizeof(getbuf));
		if (r < 0) {
			if (errno == EINTR) {
				if (stop_requested) {
					close(f);
					return -1;
				}
				continue;
			}
			{
				int err = errno;
				close(f);
				return reply("ERR %s", strerror(err));
			}
		}
		if (r == 0)
			break;
		crc = crc_update(crc, getbuf, (size_t)r);
		total += (long long)r;
	}

	if (lseek(f, 0, SEEK_SET) != 0) {
		int err = errno;
		close(f);
		return reply("ERR %s", strerror(err));
	}
	if (reply("OK %lld %08x", total, (unsigned)crc) < 0) {
		close(f);
		return -1;
	}

	/* Pass 2: stream exactly `total` bytes; abort and close port if file shrank */
	left = total;
	while (left > 0) {
		size_t want = left > (long long)sizeof(getbuf) ? sizeof(getbuf) : (size_t)left;
		r = read(f, getbuf, want);
		if (r < 0) {
			if (errno == EINTR) {
				if (stop_requested) {
					close(f);
					return -1;
				}
				continue;
			}
			close(f);
			return -1;
		}
		if (r == 0) {
			fprintf(stderr, "pocki-usbd: %s shrank during GET (%lld bytes left)\n",
				rel, left);
			close(f);
			return -1;
		}
		if (write_all(getbuf, (size_t)r) < 0) {
			close(f);
			return -1;
		}
		left -= (long long)r;
	}

	close(f);
	return 0;
}

static int cmd_put(const char *args)
{
	char rel[256], path[512], tmp[540];
	const char *sp2, *sp1, *size_str, *crc_str;
	char *end;
	unsigned long want_ul;
	long long size, left;
	size_t rel_len;
	uint32_t want, crc = 0;
	int f, i, ok = 1, io_err = 0;

	/* Parse <size> and <crc32> from the right so <path> may contain spaces */
	sp2 = strrchr(args, ' ');
	if (!sp2 || sp2 == args || sp2[1] == '\0')
		return reply("ERR usage: PUT <path> <size> <crc32>");
	sp1 = sp2;
	while (sp1 > args && sp1[-1] != ' ')
		sp1--;
	if (sp1 == args)
		return reply("ERR usage: PUT <path> <size> <crc32>");
	sp1--;

	rel_len = (size_t)(sp1 - args);
	size_str = sp1 + 1;
	crc_str = sp2 + 1;

	if (size_str == sp2 || size_str[0] < '0' || size_str[0] > '9')
		return reply("ERR usage: PUT <path> <size> <crc32>");
	errno = 0;
	end = NULL;
	size = strtoll(size_str, &end, 10);
	if (errno || end != sp2 || size < 0 || size > MAX_PUT)
		return reply("ERR usage: PUT <path> <size> <crc32>");

	if (!((crc_str[0] >= '0' && crc_str[0] <= '9') ||
	      (crc_str[0] >= 'a' && crc_str[0] <= 'f') ||
	      (crc_str[0] >= 'A' && crc_str[0] <= 'F')))
		return reply("ERR usage: PUT <path> <size> <crc32>");
	errno = 0;
	end = NULL;
	want_ul = strtoul(crc_str, &end, 16);
	if (errno || !end || *end != '\0' || want_ul != (unsigned long)(uint32_t)want_ul)
		return reply("ERR usage: PUT <path> <size> <crc32>");
	want = (uint32_t)want_ul;

	if (rel_len == 0 || rel_len >= sizeof(rel))
		return reply("ERR bad path");
	memcpy(rel, args, rel_len);
	rel[rel_len] = '\0';
	if (!safe_path(rel))
		return reply("ERR bad path");

	for (i = 0; i < n_ops; i++)
		if (strcmp(ops[i].path, rel) == 0)
			break;
	if (i == MAX_OPS)
		return reply("ERR too many pending files, COMMIT first");

	incoming(path, sizeof(path), rel);
	snprintf(tmp, sizeof(tmp), "%s.part", path);
	mkdirs_for(tmp);
	f = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (f < 0)
		return reply("ERR %s", strerror(errno));
	if (reply("READY") < 0) {
		close(f);
		unlink(tmp);
		return -1;
	}
	for (left = size; left > 0;) {
		size_t avail, take;
		if (rpos == rlen) {
			ssize_t r = fill(PAYLOAD_TIMEOUT_MS);
			if (r <= 0) {
				ok = 0;
				if (r < 0)
					io_err = 1;
				break;
			}
		}
		avail = rlen - rpos;
		take = (long long)avail < left ? avail : (size_t)left;
		crc = crc_update(crc, rbuf + rpos, take);
		if (ok == 1 && write_file_all(f, rbuf + rpos, take) < 0)
			ok = -1;
		rpos += take;
		left -= (long long)take;
	}
	if (ok == 1 && fsync(f) != 0)
		ok = -1;
	close(f);
	if (left > 0) {
		unlink(tmp);
		if (io_err)
			return -1;
		return reply("ERR transfer stopped after %lld of %lld bytes", size - left, size);
	}
	if (ok != 1) {
		unlink(tmp);
		return reply("ERR could not write to the card");
	}
	if (crc != want) {
		unlink(tmp);
		return reply("ERR checksum mismatch (got %08x)", (unsigned)crc);
	}
	if (rename(tmp, path) != 0) {
		int err = errno;
		unlink(tmp);
		return reply("ERR %s", strerror(err));
	}
	snprintf(ops[i].path, sizeof(ops[i].path), "%s", rel);
	ops[i].del = 0;
	if (i == n_ops)
		n_ops++;
	return reply("OK");
}

static int cmd_del(const char *rel)
{
	int i;
	if (!safe_path(rel))
		return reply("ERR bad path");
	for (i = 0; i < n_ops; i++)
		if (strcmp(ops[i].path, rel) == 0)
			break;
	if (i == MAX_OPS)
		return reply("ERR too many pending changes, COMMIT first");
	snprintf(ops[i].path, sizeof(ops[i].path), "%s", rel);
	ops[i].del = 1;
	if (i == n_ops)
		n_ops++;
	return reply("OK");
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
		snprintf(path, sizeof(path), "/proc/%d/comm", (int)pid);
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
	char inc_path[512];
	struct stat st;
	snprintf(inc_path, sizeof(inc_path), "%s/%s", data_dir, INCOMING);
	if (lstat(inc_path, &st) == 0) {
		if (remove_tree(inc_path) != 0)
			fprintf(stderr, "pocki-usbd: could not clear %s\n", INCOMING);
	}
	n_ops = 0;
}

static int cmd_commit(void)
{
	char src[512], dst[512];
	pid_t love;
	int i, done = 0, failed = 0;

	/* pocki-init: relaunch instead of powering off, and wait for /run/pocki-hold */
	touch("/run/pocki-hold");
	touch("/run/pocki-restart");
	love = find_love();
	if (love > 0) {
		long long deadline = now_ms() + 10000;
		kill(love, SIGTERM); /* Pockimusi saves on quit */
		while (kill(love, 0) == 0 && now_ms() < deadline)
			poll(NULL, 0, 100);
		if (kill(love, 0) == 0)
			kill(love, SIGKILL);
	} else {
		unlink("/run/pocki-restart"); /* no game to restart */
	}
	for (i = 0; i < n_ops; i++) {
		full(dst, sizeof(dst), ops[i].path);
		if (ops[i].del) {
			if (remove_tree(dst) == 0)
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
		return reply("ERR %d changes failed (%d done)", failed, done);
	return reply("OK %d", done);
}

static int open_port(void)
{
	struct termios t;
	const char *tty = getenv("POCKI_USBD_TTY");   /* for tests */
	int f = open(tty ? tty : TTY, O_RDWR | O_NOCTTY | O_CLOEXEC | O_NONBLOCK);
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
	struct sigaction sa;
	char line[600];
	int backoff_ms = 1000;

	if (argc > 1)
		data_dir = argv[1];
	signal(SIGPIPE, SIG_IGN);
	signal(SIGCHLD, SIG_DFL);
	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = on_stop_signal;
	sigemptyset(&sa.sa_mask);
	sa.sa_flags = 0; /* no SA_RESTART so poll()/read() wake immediately */
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);

	crc_init();
	clear_incoming();
	while (!stop_requested) {
		fd = open_port();
		if (fd < 0) {
			poll(NULL, 0, backoff_ms);
			if (backoff_ms < 2000)
				backoff_ms = 2000;
			else
				backoff_ms = 5000;
			continue;
		}
		backoff_ms = 1000;
		rpos = rlen = 0;
		while (!stop_requested && read_line(line, sizeof(line)) >= 0) {
			int rc = 0;
			char *arg = strchr(line, ' ');
			if (arg)
				*arg++ = 0;
			else
				arg = line + strlen(line);
			if (!*line)
				continue;
			if (!strcmp(line, "HELLO"))
				rc = cmd_hello();
			else if (!strcmp(line, "LIST"))
				rc = cmd_list(arg);
			else if (!strcmp(line, "GET"))
				rc = cmd_get(arg);
			else if (!strcmp(line, "PUT"))
				rc = cmd_put(arg);
			else if (!strcmp(line, "DEL"))
				rc = cmd_del(arg);
			else if (!strcmp(line, "COMMIT"))
				rc = cmd_commit();
			else if (!strcmp(line, "ABORT")) {
				clear_incoming();
				rc = reply("OK");
			} else
				rc = reply("ERR unknown command %s", line);
			if (rc < 0)
				break;
		}
		close(fd);
		fd = -1;
		if (!stop_requested)
			poll(NULL, 0, 1000);
	}
	return 0;
}
