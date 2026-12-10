/*
 * pocki-powerd: the hardware keys and the battery for the Pockimusi image.
 *
 *   Power key (PMIC)        save and turn off: SIGTERM to LÖVE (Pockimusi
 *                           saves on quit), wait up to 5 s, sync, power off
 *   Volume +/-              speaker/headphone level (ALSA "Line Out")
 *   Menu + volume +/-       screen brightness
 *   Battery <= 3 %, not     same as the power key
 *   charging
 *
 *   Headphones in/out       speaker off/on (ALSA "Speaker" pin switch)
 *
 * Levels are kept in <data>/conf/system.txt and restored at start.
 * Reads the input devices without grabbing them, so Pockimusi still sees
 * every button. Usage: pocki-powerd <data dir>
 *
 * On shutdown it saves, asks LÖVE to quit and exits once LÖVE is gone; PID 1
 * (pocki-init) then unmounts the data partition and turns the power off.
 *
 * pocki-powerd --since-power-on prints the seconds since the SoC came out of
 * reset (the arm64 system counter, which the bootloaders don't reset), for
 * boot timing that includes the bootloaders.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/reboot.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define MAX_DEV 16
#define BACKLIGHT "/sys/class/backlight/backlight"
#define BATTERY "/sys/class/power_supply/battery"
#define VOL_CTL "Line Out"
#define VOL_MAX 31          /* "Line Out Playback Volume" steps */
#define LOW_BATTERY 3       /* percent */
#define SPK_CTL "Speaker"   /* speaker pin switch, off while headphones are in */

static const char *data_dir = "/mnt/POCKIMUSI";
static int volume = 24;      /* 0..VOL_MAX */
static int brightness = 60;  /* percent */
static int menu_down;
static int dirty;

static int read_int(const char *path, int fallback)
{
	char buf[32];
	int fd = open(path, O_RDONLY | O_CLOEXEC), n;
	if (fd < 0)
		return fallback;
	n = read(fd, buf, sizeof(buf) - 1);
	close(fd);
	if (n <= 0)
		return fallback;
	buf[n] = 0;
	return atoi(buf);
}

static void read_str(const char *path, char *out, size_t len)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC), n;
	out[0] = 0;
	if (fd < 0)
		return;
	n = read(fd, out, len - 1);
	close(fd);
	if (n > 0) {
		out[n] = 0;
		out[strcspn(out, "\n")] = 0;
	}
}

static void write_int(const char *path, int v)
{
	char buf[32];
	int fd = open(path, O_WRONLY | O_CLOEXEC), n;
	if (fd < 0)
		return;
	n = snprintf(buf, sizeof(buf), "%d\n", v);
	if (write(fd, buf, n) < 0) { /* nothing to do */ }
	close(fd);
}

static void run(char *const argv[])
{
	pid_t pid = fork();
	if (pid == 0) {
		int null = open("/dev/null", O_WRONLY);
		if (null >= 0) { dup2(null, 1); dup2(null, 2); }
		execvp(argv[0], argv);
		_exit(127);
	}
	if (pid > 0)
		waitpid(pid, NULL, 0);
}

static void apply_volume(void)
{
	char v[16];
	snprintf(v, sizeof(v), "%d", volume);
	char *argv[] = { "amixer", "-q", "-c", "0", "sset", VOL_CTL, v, volume ? "unmute" : "mute", NULL };
	run(argv);
}

static void apply_speaker(int headphones)
{
	char *argv[] = { "amixer", "-q", "-c", "0", "sset", SPK_CTL, headphones ? "off" : "on", NULL };
	fprintf(stderr, "pocki-powerd: headphones %s\n", headphones ? "in" : "out");
	run(argv);
}

static void apply_brightness(void)
{
	int max = read_int(BACKLIGHT "/max_brightness", 0);
	if (max > 0)
		write_int(BACKLIGHT "/brightness", max * brightness / 100);
}

static void settings_path(char *out, size_t len)
{
	snprintf(out, len, "%s/conf/system.txt", data_dir);
}

static void load_settings(void)
{
	char path[512], line[128];
	FILE *f;
	settings_path(path, sizeof(path));
	f = fopen(path, "r");
	if (!f)
		return;
	while (fgets(line, sizeof(line), f)) {
		int v;
		if (sscanf(line, "volume=%d", &v) == 1 && v >= 0 && v <= VOL_MAX)
			volume = v;
		else if (sscanf(line, "brightness=%d", &v) == 1 && v >= 5 && v <= 100)
			brightness = v;
	}
	fclose(f);
}

static void save_settings(void)
{
	char path[512], tmp[520];
	FILE *f;
	if (!dirty)
		return;
	settings_path(path, sizeof(path));
	snprintf(tmp, sizeof(tmp), "%s.tmp", path);
	f = fopen(tmp, "w");
	if (!f)
		return;
	fprintf(f, "volume=%d\nbrightness=%d\n", volume, brightness);
	fflush(f);
	fsync(fileno(f));
	fclose(f);
	rename(tmp, path);
	dirty = 0;
}

static pid_t find_love(void)
{
	DIR *d = opendir("/proc");
	struct dirent *e;
	pid_t found = 0;
	if (!d)
		return 0;
	while ((e = readdir(d))) {
		char path[64], comm[32];
		pid_t pid = atoi(e->d_name);
		if (pid <= 1)
			continue;
		snprintf(path, sizeof(path), "/proc/%d/comm", pid);
		read_str(path, comm, sizeof(comm));
		if (strcmp(comm, "love") == 0) {
			found = pid;
			break;
		}
	}
	closedir(d);
	return found;
}

static void shutdown_now(const char *why)
{
	pid_t love;
	int i, fd;
	fprintf(stderr, "pocki-powerd: %s, turning off\n", why);
	/* tell PID 1 to turn off once LÖVE is gone, not to treat it as a crash */
	fd = open("/run/poweroff", O_WRONLY | O_CREAT | O_CLOEXEC, 0644);
	if (fd >= 0)
		close(fd);
	save_settings();
	love = find_love();
	if (love <= 0) {
		/* nothing for PID 1 to wait on: turn off here */
		sync();
		reboot(LINUX_REBOOT_CMD_POWER_OFF);
		_exit(0);
	}
	kill(love, SIGTERM);
	for (i = 0; i < 50 && kill(love, 0) == 0; i++)
		usleep(100000);
	if (kill(love, 0) == 0) {
		fprintf(stderr, "pocki-powerd: LÖVE still running after 5 s, killing it\n");
		kill(love, SIGKILL);
	}
	/* exit so nothing of ours holds the data partition while PID 1 unmounts */
	_exit(0);
}

static void check_battery(void)
{
	char status[32];
	int cap = read_int(BATTERY "/capacity", 100);
	read_str(BATTERY "/status", status, sizeof(status));
	if (cap <= LOW_BATTERY && strcmp(status, "Charging") != 0 && strcmp(status, "Full") != 0)
		shutdown_now("battery low");
}

static void on_key(int code, int value)
{
	if (code == BTN_MODE) {
		menu_down = value != 0;
		return;
	}
	if (value == 0)
		return;                   /* act on press and auto-repeat */
	switch (code) {
	case KEY_POWER:
		if (value == 1)
			shutdown_now("power key");
		break;
	case KEY_VOLUMEUP:
	case KEY_VOLUMEDOWN: {
		int up = code == KEY_VOLUMEUP;
		if (menu_down) {
			brightness += up ? 10 : -10;
			if (brightness < 5) brightness = 5;
			if (brightness > 100) brightness = 100;
			apply_brightness();
		} else {
			volume += up ? 1 : -1;
			if (volume < 0) volume = 0;
			if (volume > VOL_MAX) volume = VOL_MAX;
			apply_volume();
		}
		dirty = 1;
		break;
	}
	}
}

static int print_since_power_on(void)
{
#ifdef __aarch64__
	unsigned long long cnt, frq;
	__asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(cnt));
	__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(frq));
	if (frq) {
		printf("%.3f\n", (double)cnt / (double)frq);
		return 0;
	}
#endif
	return 1;
}

static int is_headphone_jack(int fd, const char *name)
{
	unsigned long sw[(SW_MAX + 8 * sizeof(long)) / (8 * sizeof(long))] = { 0 };
	size_t len = strlen(name);
	if (len < 14 || strcmp(name + len - 14, "Headphone Jack") != 0)
		return 0;
	return ioctl(fd, EVIOCGBIT(EV_SW, sizeof(sw)), sw) >= 0 &&
	       (sw[SW_HEADPHONE_INSERT / (8 * sizeof(long))] >> (SW_HEADPHONE_INSERT % (8 * sizeof(long)))) & 1;
}

int main(int argc, char **argv)
{
	struct pollfd fds[MAX_DEV];
	int n = 0, i;
	time_t last_battery = 0, last_change = 0;
	DIR *d;
	struct dirent *e;

	if (argc > 1 && strcmp(argv[1], "--since-power-on") == 0)
		return print_since_power_on();
	if (argc > 1)
		data_dir = argv[1];
	signal(SIGCHLD, SIG_DFL);

	load_settings();
	apply_volume();
	apply_brightness();

	d = opendir("/dev/input");
	while (d && (e = readdir(d)) && n < MAX_DEV) {
		char path[300], name[64] = "";
		int fd;
		if (strncmp(e->d_name, "event", 5) != 0)
			continue;
		snprintf(path, sizeof(path), "/dev/input/%s", e->d_name);
		fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
		if (fd < 0)
			continue;
		ioctl(fd, EVIOCGNAME(sizeof(name)), name);
		if (is_headphone_jack(fd, name)) {
			unsigned long sw[(SW_MAX + 8 * sizeof(long)) / (8 * sizeof(long))] = { 0 };
			ioctl(fd, EVIOCGSW(sizeof(sw)), sw);
			apply_speaker((sw[SW_HEADPHONE_INSERT / (8 * sizeof(long))] >>
				       (SW_HEADPHONE_INSERT % (8 * sizeof(long)))) & 1);
		} else if (strcmp(name, "axp20x-pek") && strcmp(name, "gpio-keys-volume") &&
			   strcmp(name, "gpio-keys-gamepad")) {
			close(fd);
			continue;
		}
		fds[n].fd = fd;
		fds[n].events = POLLIN;
		n++;
	}
	if (d)
		closedir(d);

	for (;;) {
		time_t now;
		int r = poll(fds, n, 5000);
		if (r < 0 && errno != EINTR)
			break;
		for (i = 0; r > 0 && i < n; i++) {
			struct input_event ev[16];
			ssize_t len;
			if (!(fds[i].revents & POLLIN))
				continue;
			while ((len = read(fds[i].fd, ev, sizeof(ev))) > 0) {
				int k;
				for (k = 0; k < (int)(len / sizeof(ev[0])); k++)
					if (ev[k].type == EV_SW && ev[k].code == SW_HEADPHONE_INSERT)
						apply_speaker(ev[k].value != 0);
					else if (ev[k].type == EV_KEY) {
						on_key(ev[k].code, ev[k].value);
						if (dirty)
							last_change = time(NULL);
					}
			}
		}
		now = time(NULL);
		if (dirty && now - last_change >= 3)
			save_settings();
		if (now - last_battery >= 30) {
			last_battery = now;
			check_battery();
		}
	}
	return 0;
}
