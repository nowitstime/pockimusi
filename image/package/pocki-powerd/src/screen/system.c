/* system.c: the buttons, the save thread, files and "please quit". */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <linux/input.h>
#include "pockiscreen.h"

/* ---- quit ---------------------------------------------------------------- */
static volatile sig_atomic_t quit_asked;

static void on_signal(int sig)
{
	(void)sig;
	quit_asked = 1;
}

/* SIGTERM means save and quit, as it does to LÖVE. pocki-powerd and pocki-usbd
 * look for a process called "love" to send it to, so take that name. */
API void ps_init(void)
{
	struct sigaction sa = {0};
	sa.sa_handler = on_signal;
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);
	prctl(PR_SET_NAME, "love");
}

API int ps_quit_asked(void)
{
	int q = quit_asked;
	quit_asked = 0;
	return q;
}

/* ---- buttons -------------------------------------------------------------- */
#define NBITS(n) (((n) + 8 * sizeof(long)) / (8 * sizeof(long)))
#define TEST(a, bit) ((a)[(bit) / (8 * sizeof(long))] >> ((bit) % (8 * sizeof(long))) & 1)

static int pad = -1;
static long long pad_next_look;
static uint8_t pad_down[KEY_CNT];
static int resync; /* > 0: comparing what's held, from this code on */

static long long now_ms(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000ll + t.tv_nsec / 1000000;
}

/* The built-in buttons: the first input device with a bottom face button */
static void pad_open(void)
{
	int i;
	long long now = now_ms();
	if (now < pad_next_look)
		return;
	pad_next_look = now + 1000;
	if (getenv("POCKISCREEN_PAD")) { /* tests: a pipe of input events */
		pad = open(getenv("POCKISCREEN_PAD"), O_RDONLY | O_NONBLOCK | O_CLOEXEC);
		return;
	}
	for (i = 0; i < 32; i++) {
		char path[32];
		unsigned long keys[NBITS(KEY_CNT)] = {0};
		snprintf(path, sizeof(path), "/dev/input/event%d", i);
		pad = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
		if (pad < 0)
			continue;
		if (ioctl(pad, EVIOCGBIT(EV_KEY, sizeof(keys)), keys) >= 0 &&
		    TEST(keys, BTN_SOUTH) && TEST(keys, BTN_START)) {
			resync = 1; /* already held at the start counts */
			return;
		}
		close(pad);
		pad = -1;
	}
}

API int ps_pad_present(void)
{
	if (pad < 0)
		pad_open();
	return pad >= 0;
}

/* The next button change: its Linux code in *code, 1 = pressed, 0 = released.
 * Returns 0 when there is none. */
API int ps_pad_event(int *code, int *down)
{
	struct input_event e;
	static unsigned long held[NBITS(KEY_CNT)];

	if (!ps_pad_present())
		return 0;
	for (;;) {
		ssize_t n;
		if (resync) {
			if (resync == 1) {
				memset(held, 0, sizeof(held));
				ioctl(pad, EVIOCGKEY(sizeof(held)), held);
			}
			for (; resync < KEY_CNT; resync++) {
				int now = TEST(held, resync) ? 1 : 0;
				if (now != pad_down[resync]) {
					pad_down[resync] = now;
					*code = resync++;
					*down = now;
					return 1;
				}
			}
			resync = 0;
		}
		n = read(pad, &e, sizeof(e));
		if (n != (ssize_t)sizeof(e)) {
			if (n < 0 && (errno == EAGAIN || errno == EINTR))
				return 0;
			close(pad); /* unplugged: let go of everything */
			pad = -1;
			for (n = 0; n < KEY_CNT; n++)
				if (pad_down[n]) {
					pad_down[n] = 0;
					*code = n;
					*down = 0;
					return 1;
				}
			return 0;
		}
		if (e.type == EV_SYN && e.code == SYN_DROPPED) {
			resync = 1; /* the kernel lost some: ask what's held */
			continue;
		}
		if (e.type != EV_KEY || e.value == 2 || e.code >= KEY_CNT)
			continue;
		if (pad_down[e.code] == !!e.value)
			continue;
		pad_down[e.code] = !!e.value;
		*code = e.code;
		*down = !!e.value;
		return 1;
	}
}

/* ---- time ----------------------------------------------------------------- */
API double ps_time(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec * 1e-9;
}

API void ps_sleep(double s)
{
	struct timespec t;
	if (!(s > 0))
		return;
	t.tv_sec = (time_t)s;
	t.tv_nsec = (long)((s - (double)t.tv_sec) * 1e9);
	nanosleep(&t, NULL); /* a signal may cut it short: that's a quit */
}

/* ---- files ---------------------------------------------------------------- */
/* 0 nothing there, 1 file, 2 folder, 3 other */
API int ps_stat(const char *path, double *size, double *modtime)
{
	struct stat st;
	if (stat(path, &st))
		return 0;
	*size = st.st_size;
	*modtime = st.st_mtime;
	return S_ISREG(st.st_mode) ? 1 : S_ISDIR(st.st_mode) ? 2 : 3;
}

/* Make a folder and the ones above it */
API int ps_mkdir(const char *path)
{
	char p[1024];
	char *s;
	struct stat st;
	if (snprintf(p, sizeof(p), "%s", path) >= (int)sizeof(p))
		return 0;
	for (s = p + 1; *s; s++)
		if (*s == '/') {
			*s = 0;
			mkdir(p, 0755);
			*s = '/';
		}
	mkdir(p, 0755);
	return stat(p, &st) == 0 && S_ISDIR(st.st_mode);
}

/* Folder contents, one name per call (null: done) */
API void *ps_dir_open(const char *path)
{
	return opendir(path);
}

API const char *ps_dir_next(void *d)
{
	struct dirent *e;
	while ((e = readdir(d)))
		if (strcmp(e->d_name, ".") && strcmp(e->d_name, ".."))
			return e->d_name;
	closedir(d);
	return NULL;
}

/* 0 or an errno */
API int ps_write(const char *path, const char *data, size_t len, int append)
{
	int fd = open(path, O_WRONLY | O_CREAT | O_CLOEXEC | (append ? O_APPEND : O_TRUNC), 0644);
	int err = 0;
	if (fd < 0)
		return errno;
	while (len) {
		ssize_t n = write(fd, data, len);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			err = errno;
			break;
		}
		data += n;
		len -= n;
	}
	if (close(fd) && !err)
		err = errno;
	return err;
}

API const char *ps_strerror(int err)
{
	return strerror(err);
}

/* ---- the save thread (src/filewriter.lua) ---------------------------------- */
/* The SD card can take a quarter of a second a file, so writes happen here, in
 * the order they were asked for, and the picture carries on. */
struct job {
	struct job *next;
	int id, remove, err;
	size_t len;
	char *path, *data;
};
static struct {
	struct job *first, **last;
} todo = {NULL, &todo.first}, done = {NULL, &done.first};
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t todo_more = PTHREAD_COND_INITIALIZER, done_more;
static int writer_up;

static void *writer(void *arg)
{
	(void)arg;
	prctl(PR_SET_NAME, "filewriter");
	pthread_mutex_lock(&lock);
	for (;;) {
		struct job *j;
		while (!todo.first)
			pthread_cond_wait(&todo_more, &lock);
		j = todo.first;
		todo.first = j->next;
		if (!todo.first)
			todo.last = &todo.first;
		pthread_mutex_unlock(&lock);

		if (j->remove)
			unlink(j->path); /* already gone is fine */
		else
			j->err = ps_write(j->path, j->data, j->len, 0);

		pthread_mutex_lock(&lock);
		j->next = NULL;
		*done.last = j;
		done.last = &j->next;
		pthread_cond_signal(&done_more);
	}
	return NULL;
}

API int ps_writer_start(void)
{
	pthread_condattr_t a;
	pthread_attr_t ta;
	pthread_t t;
	sigset_t all, old;
	if (writer_up)
		return 1;
	pthread_condattr_init(&a);
	pthread_condattr_setclock(&a, CLOCK_MONOTONIC);
	pthread_cond_init(&done_more, &a);
	pthread_attr_init(&ta);
	pthread_attr_setdetachstate(&ta, PTHREAD_CREATE_DETACHED);
	sigfillset(&all); /* signals go to the main thread */
	pthread_sigmask(SIG_SETMASK, &all, &old);
	writer_up = pthread_create(&t, &ta, writer, NULL) == 0;
	pthread_sigmask(SIG_SETMASK, &old, NULL);
	return writer_up;
}

/* data null: remove the file */
API int ps_job(int id, const char *path, const char *data, size_t len)
{
	struct job *j = calloc(1, sizeof(*j));
	if (!j)
		return 0;
	j->id = id;
	j->remove = !data;
	j->len = len;
	j->path = strdup(path);
	j->data = data ? malloc(len + 1) : NULL;
	if (!j->path || (data && !j->data)) {
		free(j->path);
		free(j->data);
		free(j);
		return 0;
	}
	if (data)
		memcpy(j->data, data, len);
	pthread_mutex_lock(&lock);
	*todo.last = j;
	todo.last = &j->next;
	pthread_cond_signal(&todo_more);
	pthread_mutex_unlock(&lock);
	return 1;
}

/* A finished job, waiting up to `ms` for one. Returns its id (0: none yet) and
 * the errno in *err. */
API int ps_job_done(int ms, int *err)
{
	struct job *j;
	int id = 0;
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	t.tv_sec += ms / 1000;
	t.tv_nsec += (ms % 1000) * 1000000l;
	if (t.tv_nsec >= 1000000000l) {
		t.tv_nsec -= 1000000000l;
		t.tv_sec++;
	}
	pthread_mutex_lock(&lock);
	while (!done.first && ms > 0)
		if (pthread_cond_timedwait(&done_more, &lock, &t))
			break;
	j = done.first;
	if (j) {
		done.first = j->next;
		if (!done.first)
			done.last = &done.first;
	}
	pthread_mutex_unlock(&lock);
	if (j) {
		id = j->id;
		*err = j->err;
		free(j->path);
		free(j->data);
		free(j);
	}
	return id;
}
