/*
 * pocki-powerd: the hardware keys, audio mixer and battery daemon for the
 * Pockimusi appliance image.
 *
 *   Power key (PMIC), held  save and turn off: SIGTERM to LÖVE (Pockimusi
 *   for 0.5 s               saves on quit), wait up to 10 s, then PID 1
 *                           unmounts and powers off
 *   Volume +/-              speaker/headphone level (ALSA "Line Out" + USB)
 *   Menu + volume +/-       screen brightness (5 <-> 10 <-> 20 ... <-> 100 %)
 *   Battery <= 3 %, not     same as the power key (at boot: exits 2 with
 *   charging / no ext pwr   /run/poweroff so PID 1 powers off immediately)
 *
 *   Headphones in/out       speaker off/on (ALSA "Speaker" pin switch)
 *
 * Volume and brightness repeat while held (in software if the kernel doesn't
 * auto-repeat), and every change is written to /run/pocki-osd for Pockimusi's
 * on-screen pop-up: seq, kind (volume|brightness), value, max, muted.
 *
 * Levels are kept in <data>/conf/system.txt and restored at start.
 * Reads the input devices without grabbing them, so Pockimusi still sees
 * every button. Usage:
 *   pocki-powerd [--background <pidfile>] [<data dir>]
 *
 * On shutdown it creates /run/poweroff, saves settings, waits for any active
 * pocki-usbd COMMIT (/run/pocki-hold), asks LÖVE to quit and exits once LÖVE
 * is gone; PID 1 (pocki-init) then unmounts the data partition and turns off.
 *
 * Helper modes:
 *   --since-power-on               seconds since SoC reset (arm64 cntvct_el0)
 *   --held <key code>              exit 0 if key is held on any evdev, else 1
 *   --fat-dirty <block dev>        exit 0 if FAT32 dirty bit (byte 0x41) is set
 *   --find-part <mbr hex> <num>    print /dev/mmcblk*p<num> matching MBR sig
 */
#define _GNU_SOURCE
#include <alsa/asoundlib.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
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
static int bl_max = -1;
static int menu_down;
static int dirty;
static snd_mixer_t *codec_mixer;
static snd_mixer_t *usb_mixer;
static char codec_card_hw[32];
static char codec_card_id[64];
static unsigned osd_seq;
static volatile sig_atomic_t stop_requested = 0;

/* hold-to-repeat for the volume keys, power hold, settings save, battery */
#define REPEAT_DELAY_MS 400
#define REPEAT_RATE_MS 100
#define POWER_HOLD_MS 500
#define SAVE_DELAY_MS 3000
static int held_key;                 /* KEY_VOLUMEUP/DOWN being held, or 0 */
static long long held_next;          /* when the next software repeat is due */
static int kernel_repeats;           /* the kernel sent value=2: no software repeat */
static long long power_down_at;      /* when the power key went down, or 0 */
static long long last_change_ms;     /* last volume/brightness change */
static long long last_battery_ms;    /* last battery check */
static long long battery_interval_ms = 30000;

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

static int read_int(const char *path, int fallback)
{
	char buf[32];
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	ssize_t n;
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
	int fd;
	ssize_t n;
	if (len == 0)
		return;
	out[0] = 0;
	fd = open(path, O_RDONLY | O_CLOEXEC);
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
	if (n > 0 && write(fd, buf, (size_t)n) < 0) { /* nothing to do */ }
	close(fd);
}

static void find_codec_card(char *out, size_t len)
{
	int card = -1;
	char fallback_id[64] = "";
	snd_ctl_card_info_t *info;

	snd_ctl_card_info_alloca(&info);
	codec_card_id[0] = 0;
	snprintf(out, len, "hw:0");

	while (snd_card_next(&card) >= 0 && card >= 0) {
		char hw[32];
		snd_ctl_t *ctl;
		snprintf(hw, sizeof(hw), "hw:%d", card);
		if (snd_ctl_open(&ctl, hw, 0) < 0)
			continue;
		if (snd_ctl_card_info(ctl, info) == 0) {
			const char *id = snd_ctl_card_info_get_id(info);
			const char *name = snd_ctl_card_info_get_name(info);
			if (card == 0 && id)
				snprintf(fallback_id, sizeof(fallback_id), "%s", id);
			if (!((id && strcasestr(id, "hdmi")) ||
			      (name && strcasestr(name, "hdmi"))) &&
			    ((id && (strcasestr(id, "audiocodec") ||
				     strcasestr(id, "sun4i") ||
				     strcasestr(id, "H616"))) ||
			     (name && (strcasestr(name, "audiocodec") ||
				       strcasestr(name, "sun4i") ||
				       strcasestr(name, "H616"))))) {
				snprintf(out, len, "hw:%d", card);
				if (id)
					snprintf(codec_card_id, sizeof(codec_card_id), "%s", id);
				snd_ctl_close(ctl);
				return;
			}
		}
		snd_ctl_close(ctl);
	}
	if (fallback_id[0])
		snprintf(codec_card_id, sizeof(codec_card_id), "%s", fallback_id);
}

static int open_mixer(snd_mixer_t **mp, const char *dev)
{
	snd_mixer_t *m = NULL;
	if (snd_mixer_open(&m, 0) < 0)
		return -1;
	if (snd_mixer_attach(m, dev) < 0 ||
	    snd_mixer_selem_register(m, NULL, NULL) < 0 ||
	    snd_mixer_load(m) < 0) {
		snd_mixer_close(m);
		return -1;
	}
	*mp = m;
	return 0;
}

static void close_mixers(void)
{
	if (codec_mixer) {
		snd_mixer_close(codec_mixer);
		codec_mixer = NULL;
	}
	if (usb_mixer) {
		snd_mixer_close(usb_mixer);
		usb_mixer = NULL;
	}
}

static snd_mixer_elem_t *find_selem(snd_mixer_t *m, const char *name)
{
	snd_mixer_selem_id_t *sid;
	if (!m)
		return NULL;
	snd_mixer_selem_id_alloca(&sid);
	snd_mixer_selem_id_set_index(sid, 0);
	snd_mixer_selem_id_set_name(sid, name);
	return snd_mixer_find_selem(m, sid);
}

static snd_mixer_elem_t *codec_elem(const char *name)
{
	if (!codec_mixer) {
		if (!codec_card_hw[0])
			find_codec_card(codec_card_hw, sizeof(codec_card_hw));
		open_mixer(&codec_mixer, codec_card_hw);
	}
	return find_selem(codec_mixer, name);
}

static snd_mixer_elem_t *find_usb_vol_elem(snd_mixer_t *m)
{
	static const char *const names[] = { "PCM", "Master", "Headphone", "Speaker" };
	size_t i;
	snd_mixer_elem_t *e;
	if (!m)
		return NULL;
	for (i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
		e = find_selem(m, names[i]);
		if (e && snd_mixer_selem_has_playback_volume(e))
			return e;
	}
	for (e = snd_mixer_first_elem(m); e; e = snd_mixer_elem_next(e)) {
		if (snd_mixer_selem_has_playback_volume(e))
			return e;
	}
	return NULL;
}

static void apply_usb_volume(void)
{
	snd_mixer_elem_t *e;
	long min = 0, max = 0, val;
	if (!usb_mixer)
		return;
	e = find_usb_vol_elem(usb_mixer);
	if (!e)
		return;
	if (snd_mixer_selem_get_playback_volume_range(e, &min, &max) == 0 && max >= min) {
		val = min + (long)(((long long)(max - min) * volume + VOL_MAX / 2) / VOL_MAX);
		if (val < min)
			val = min;
		if (val > max)
			val = max;
		snd_mixer_selem_set_playback_volume_all(e, val);
	}
	if (snd_mixer_selem_has_playback_switch(e))
		snd_mixer_selem_set_playback_switch_all(e, volume > 0);
}

static void apply_volume(void)
{
	snd_mixer_elem_t *e = codec_elem(VOL_CTL);
	if (e) {
		snd_mixer_selem_set_playback_volume_all(e, volume);
		if (snd_mixer_selem_has_playback_switch(e))
			snd_mixer_selem_set_playback_switch_all(e, volume > 0);
	}
	apply_usb_volume();
}

/* Headphones in: turn the "Speaker" pin off. The codec then drops the
 * amplifier's PA GPIO and the sound goes to the jack (kernel patch 40003
 * keeps the jack's supply, cldo1, on; without it the jack went silent). */
static void apply_speaker(int headphones)
{
	snd_mixer_elem_t *e = codec_elem(SPK_CTL);
	fprintf(stderr, "pocki-powerd: headphones %s\n", headphones ? "in" : "out");
	if (e && snd_mixer_selem_has_playback_switch(e))
		snd_mixer_selem_set_playback_switch_all(e, !headphones);
}

static void init_audio(int headphones_in)
{
	const char *alsa_card;
	snd_mixer_elem_t *e;

	find_codec_card(codec_card_hw, sizeof(codec_card_hw));
	if (open_mixer(&codec_mixer, codec_card_hw) == 0) {
		e = find_selem(codec_mixer, "DAC");
		if (e) {
			long min = 0, max = 0;
			if (snd_mixer_selem_has_playback_volume(e) &&
			    snd_mixer_selem_get_playback_volume_range(e, &min, &max) == 0)
				snd_mixer_selem_set_playback_volume_all(e, max);
			if (snd_mixer_selem_has_playback_switch(e))
				snd_mixer_selem_set_playback_switch_all(e, 1);
		}
		/* Set Speaker switch before unmuting Line Out so booting with
		 * headphones plugged in never unmutes the internal speaker. */
		apply_speaker(headphones_in);
	}

	alsa_card = getenv("ALSA_CARD");
	if (alsa_card && alsa_card[0] &&
	    (codec_card_id[0] == 0 || strcmp(alsa_card, codec_card_id) != 0) &&
	    strcmp(alsa_card, codec_card_hw + 3) != 0) {
		char dev[96];
		snprintf(dev, sizeof(dev), "hw:%s", alsa_card);
		if (open_mixer(&usb_mixer, dev) < 0)
			fprintf(stderr, "pocki-powerd: could not open USB mixer %s\n", dev);
	}

	apply_volume();
}

/* Pockimusi polls this to show its volume/brightness pop-up */
static void write_osd(const char *kind, int value, int max, int muted)
{
	char buf[128];
	int fd, n;
	n = snprintf(buf, sizeof(buf), "seq=%u\nkind=%s\nvalue=%d\nmax=%d\nmuted=%d\n",
		     osd_seq, kind, value, max, muted);
	if (n <= 0 || (size_t)n >= sizeof(buf))
		return;
	fd = open("/run/pocki-osd.tmp", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd < 0)
		return;
	if (write(fd, buf, (size_t)n) != (ssize_t)n) { /* the next change writes it again */ }
	close(fd);
	rename("/run/pocki-osd.tmp", "/run/pocki-osd");
}

static void apply_brightness(void)
{
	int raw;
	if (bl_max < 0)
		bl_max = read_int(BACKLIGHT "/max_brightness", 0);
	if (bl_max <= 0)
		return;
	raw = (int)(((long long)bl_max * brightness + 50) / 100);
	if (brightness > 0 && raw < 1)
		raw = 1;
	write_int(BACKLIGHT "/brightness", raw);
}

static void load_settings(void)
{
	char path[512], line[128];
	FILE *f;
	snprintf(path, sizeof(path), "%s/conf/system.txt", data_dir);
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
	char dir[512], path[530], tmp[540];
	FILE *f;
	int dfd;
	if (!dirty)
		return;
	snprintf(dir, sizeof(dir), "%s/conf", data_dir);
	snprintf(path, sizeof(path), "%s/system.txt", dir);
	snprintf(tmp, sizeof(tmp), "%s.tmp", path);
	f = fopen(tmp, "w");
	if (!f) {
		fprintf(stderr, "pocki-powerd: could not save %s: %s\n", path, strerror(errno));
		dirty = 0;
		return;
	}
	fprintf(f, "volume=%d\nbrightness=%d\n", volume, brightness);
	fflush(f);
	fsync(fileno(f));
	fclose(f);
	if (rename(tmp, path) != 0) {
		fprintf(stderr, "pocki-powerd: could not rename %s: %s\n", path, strerror(errno));
		unlink(tmp);
	} else {
		dfd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
		if (dfd >= 0) {
			fsync(dfd);
			close(dfd);
		}
	}
	dirty = 0;
}

static void create_poweroff_flag(void)
{
	int fd = open("/run/poweroff", O_WRONLY | O_CREAT | O_CLOEXEC, 0644);
	if (fd >= 0)
		close(fd);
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
		snprintf(path, sizeof(path), "/proc/%d/comm", (int)pid);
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
	int i;

	fprintf(stderr, "pocki-powerd: %s, turning off\n", why);
	fflush(stderr);
	/* tell PID 1 to turn off once LÖVE is gone, not to treat it as a crash */
	create_poweroff_flag();
	save_settings();

	/* wait up to 15 s if pocki-usbd COMMIT holds /run/pocki-hold */
	if (access("/run/pocki-hold", F_OK) == 0) {
		fprintf(stderr, "pocki-powerd: waiting for active USB commit\n");
		fflush(stderr);
		for (i = 0; i < 150 && access("/run/pocki-hold", F_OK) == 0; i++)
			usleep(100000);
	}

	love = find_love();
	if (love > 0) {
		kill(love, SIGTERM);
		for (i = 0; i < 100 && kill(love, 0) == 0; i++)
			usleep(100000);
		if (kill(love, 0) == 0) {
			fprintf(stderr, "pocki-powerd: LÖVE still running after 10 s, killing it\n");
			kill(love, SIGKILL);
		}
	}
	close_mixers();
	fflush(stderr);
	/* PID 1 watches /run/poweroff and owns sync + umount + poweroff -f */
	_exit(0);
}

/* any external supply (USB, mains) plugged in? The AXP717 can report the
 * battery "Not charging" while plugged in (e.g. too warm), so don't go by
 * the battery status alone */
static int external_power(void)
{
	DIR *d = opendir("/sys/class/power_supply");
	struct dirent *e;
	int on = 0;
	if (!d)
		return 0;
	while (!on && (e = readdir(d))) {
		char path[300], type[32];
		if (e->d_name[0] == '.')
			continue;
		snprintf(path, sizeof(path), "/sys/class/power_supply/%s/type", e->d_name);
		read_str(path, type, sizeof(type));
		if (strcmp(type, "Battery") == 0)
			continue;
		snprintf(path, sizeof(path), "/sys/class/power_supply/%s/online", e->d_name);
		on = read_int(path, 0) == 1;
	}
	closedir(d);
	return on;
}

static int check_battery_low(void)
{
	char status[32];
	int cap = read_int(BATTERY "/capacity", 100);
	battery_interval_ms = cap > 15 ? 60000 : 30000;
	if (cap > LOW_BATTERY)
		return 0;
	read_str(BATTERY "/status", status, sizeof(status));
	return strcmp(status, "Charging") != 0 &&
	       strcmp(status, "Full") != 0 &&
	       !external_power();
}

static void check_battery(void)
{
	if (check_battery_low())
		shutdown_now("battery low");
}

static void step_volume_or_brightness(int up)
{
	osd_seq++;
	if (menu_down) {
		if (up) {
			if (brightness < 10)
				brightness = 10;
			else
				brightness += 10;
			if (brightness > 100)
				brightness = 100;
		} else {
			brightness -= 10;
			if (brightness < 5)
				brightness = 5;
		}
		apply_brightness();
		write_osd("brightness", brightness, 100, 0);
	} else {
		volume += up ? 1 : -1;
		if (volume < 0)
			volume = 0;
		if (volume > VOL_MAX)
			volume = VOL_MAX;
		apply_volume();
		write_osd("volume", volume, VOL_MAX, volume == 0);
	}
	dirty = 1;
	last_change_ms = now_ms();
}

static void on_key(int code, int value)
{
	switch (code) {
	case BTN_MODE:
		menu_down = value != 0;
		break;
	case KEY_POWER:
		/* act once it has been held POWER_HOLD_MS (see the poll loop) */
		power_down_at = value == 1 ? now_ms() : (value == 0 ? 0 : power_down_at);
		break;
	case KEY_VOLUMEUP:
	case KEY_VOLUMEDOWN:
		if (value == 1) {
			held_key = code;
			held_next = now_ms() + REPEAT_DELAY_MS;
			step_volume_or_brightness(code == KEY_VOLUMEUP);
		} else if (value == 2) {
			kernel_repeats = 1;
			step_volume_or_brightness(code == KEY_VOLUMEUP);
		} else if (held_key == code) {
			held_key = 0;
		}
		break;
	}
}

/* ms until the earliest pending deadline (repeat, power hold, save, battery) */
static int next_timeout(void)
{
	long long now = now_ms();
	long long due = last_battery_ms + battery_interval_ms;
	long long diff;

	if (held_key && !kernel_repeats && held_next < due)
		due = held_next;
	if (power_down_at && power_down_at + POWER_HOLD_MS < due)
		due = power_down_at + POWER_HOLD_MS;
	if (dirty && last_change_ms + SAVE_DELAY_MS < due)
		due = last_change_ms + SAVE_DELAY_MS;

	diff = due - now;
	if (diff <= 0)
		return 0;
	if (diff > INT_MAX)
		return INT_MAX;
	return (int)diff;
}

static void run_timers(void)
{
	long long now = now_ms();
	if (power_down_at && now - power_down_at >= POWER_HOLD_MS)
		shutdown_now("power key");
	if (held_key && !kernel_repeats && now >= held_next) {
		held_next = now + REPEAT_RATE_MS;
		step_volume_or_brightness(held_key == KEY_VOLUMEUP);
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

static int key_held(int code)
{
	unsigned long keys[(KEY_MAX + 8 * sizeof(long)) / (8 * sizeof(long))];
	DIR *d = opendir("/dev/input");
	struct dirent *e;
	int held = 0;

	if (code <= 0 || code > KEY_MAX)
		return 0;
	while (d && !held && (e = readdir(d))) {
		char path[300];
		int fd;
		if (strncmp(e->d_name, "event", 5) != 0)
			continue;
		snprintf(path, sizeof(path), "/dev/input/%s", e->d_name);
		fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
		if (fd < 0)
			continue;
		memset(keys, 0, sizeof(keys));
		if (ioctl(fd, EVIOCGKEY(sizeof(keys)), keys) >= 0 &&
		    (keys[code / (8 * sizeof(long))] >> (code % (8 * sizeof(long)))) & 1)
			held = 1;
		close(fd);
	}
	if (d)
		closedir(d);
	return held;
}

static int fat_dirty(const char *dev)
{
	unsigned char b = 0;
	int fd = open(dev, O_RDONLY | O_CLOEXEC);
	ssize_t n;
	if (fd < 0)
		return 1;
	n = pread(fd, &b, 1, 65);
	close(fd);
	return (n == 1 && (b & 1) != 0) ? 0 : 1;
}

static int find_part(const char *sig_hex, const char *part_str)
{
	char *end = NULL;
	unsigned long long sig_ull;
	long part_l;
	uint32_t want_sig;
	int part_num;
	DIR *d;
	struct dirent *e;

	if (!((sig_hex[0] >= '0' && sig_hex[0] <= '9') ||
	      (sig_hex[0] >= 'a' && sig_hex[0] <= 'f') ||
	      (sig_hex[0] >= 'A' && sig_hex[0] <= 'F')) ||
	    part_str[0] < '0' || part_str[0] > '9')
		return 1;
	errno = 0;
	sig_ull = strtoull(sig_hex, &end, 16);
	if (errno || !end || *end != '\0' || sig_ull > 0xffffffffULL)
		return 1;
	want_sig = (uint32_t)sig_ull;

	errno = 0;
	end = NULL;
	part_l = strtol(part_str, &end, 10);
	if (errno || !end || *end != '\0' || part_l <= 0 || part_l > 128)
		return 1;
	part_num = (int)part_l;

	d = opendir("/sys/block");
	if (!d)
		return 1;
	while ((e = readdir(d))) {
		char dev[300], part[320];
		unsigned char b[4];
		int fd;
		ssize_t n;
		uint32_t sig;

		if (strncmp(e->d_name, "mmcblk", 6) != 0)
			continue;
		if (strstr(e->d_name, "boot") || strstr(e->d_name, "rpmb"))
			continue;
		snprintf(dev, sizeof(dev), "/dev/%s", e->d_name);
		fd = open(dev, O_RDONLY | O_CLOEXEC);
		if (fd < 0)
			continue;
		n = pread(fd, b, sizeof(b), 440);
		close(fd);
		if (n != 4)
			continue;
		sig = (uint32_t)b[0] | ((uint32_t)b[1] << 8) |
		      ((uint32_t)b[2] << 16) | ((uint32_t)b[3] << 24);
		if (sig != want_sig)
			continue;
		snprintf(part, sizeof(part), "/dev/%sp%d", e->d_name, part_num);
		if (access(part, F_OK) == 0) {
			printf("%s\n", part);
			closedir(d);
			return 0;
		}
	}
	closedir(d);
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

static void write_pidfile(const char *path, pid_t pid)
{
	char buf[32];
	int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	int n;
	if (fd < 0)
		return;
	n = snprintf(buf, sizeof(buf), "%d\n", (int)pid);
	if (n > 0 && write(fd, buf, (size_t)n) < 0) { /* ignore */ }
	close(fd);
}

int main(int argc, char **argv)
{
	struct pollfd fds[MAX_DEV];
	struct sigaction sa;
	const char *pidfile = NULL;
	int n = 0, i, argi = 1, initial_hp = 0;
	DIR *d;
	struct dirent *e;

	if (argc > 1 && strcmp(argv[1], "--since-power-on") == 0)
		return print_since_power_on();
	if (argc > 1 && strcmp(argv[1], "--held") == 0)
		return (argc > 2 && key_held(atoi(argv[2]))) ? 0 : 1;
	if (argc > 1 && strcmp(argv[1], "--fat-dirty") == 0)
		return argc > 2 ? fat_dirty(argv[2]) : 1;
	if (argc > 1 && strcmp(argv[1], "--find-part") == 0)
		return argc > 3 ? find_part(argv[2], argv[3]) : 1;

	while (argi < argc) {
		if (strcmp(argv[argi], "--background") == 0) {
			if (argi + 1 >= argc) {
				fprintf(stderr, "pocki-powerd: --background requires a pidfile\n");
				return 1;
			}
			pidfile = argv[argi + 1];
			argi += 2;
		} else {
			data_dir = argv[argi];
			argi++;
		}
	}

	signal(SIGCHLD, SIG_DFL);
	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = on_stop_signal;
	sigemptyset(&sa.sa_mask);
	sa.sa_flags = 0; /* no SA_RESTART so poll() wakes immediately with EINTR */
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);

	load_settings();
	if (check_battery_low()) {
		create_poweroff_flag();
		fprintf(stderr, "pocki-powerd: battery low at boot, turning off\n");
		fflush(stderr);
		return 2;
	}
	last_battery_ms = now_ms();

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
		name[sizeof(name) - 1] = 0;
		if (is_headphone_jack(fd, name)) {
			unsigned long sw[(SW_MAX + 8 * sizeof(long)) / (8 * sizeof(long))] = { 0 };
			if (ioctl(fd, EVIOCGSW(sizeof(sw)), sw) >= 0 &&
			    ((sw[SW_HEADPHONE_INSERT / (8 * sizeof(long))] >>
			      (SW_HEADPHONE_INSERT % (8 * sizeof(long)))) & 1))
				initial_hp = 1;
		} else if (strcmp(name, "axp20x-pek") && strcmp(name, "gpio-keys-volume") &&
			   strcmp(name, "gpio-keys-gamepad")) {
			close(fd);
			continue;
		}
		fds[n].fd = fd;
		fds[n].events = POLLIN;
		fds[n].revents = 0;
		n++;
	}
	if (d)
		closedir(d);

	init_audio(initial_hp);
	apply_brightness();

	if (pidfile && !stop_requested) {
		pid_t pid;
		fflush(stderr);
		pid = fork();
		if (pid < 0) {
			fprintf(stderr, "pocki-powerd: fork failed: %s\n", strerror(errno));
			close_mixers();
			for (i = 0; i < n; i++)
				close(fds[i].fd);
			return 1;
		}
		if (pid > 0) {
			write_pidfile(pidfile, pid);
			_exit(0);
		}
		setsid();
	}

	while (!stop_requested) {
		long long now;
		int r = poll(fds, (nfds_t)n, next_timeout());
		if (stop_requested)
			break;
		if (r < 0) {
			if (errno == EINTR)
				continue;
			break;
		}
		for (i = 0; r > 0 && i < n; i++) {
			struct input_event ev[16];
			ssize_t len;
			int dead = 0;

			if (fds[i].revents & (POLLHUP | POLLERR | POLLNVAL)) {
				dead = 1;
			} else if (fds[i].revents & POLLIN) {
				for (;;) {
					len = read(fds[i].fd, ev, sizeof(ev));
					if (len > 0) {
						int k;
						for (k = 0; k < (int)(len / (ssize_t)sizeof(ev[0])); k++) {
							if (ev[k].type == EV_SW &&
							    ev[k].code == SW_HEADPHONE_INSERT)
								apply_speaker(ev[k].value != 0);
							else if (ev[k].type == EV_KEY)
								on_key(ev[k].code, ev[k].value);
						}
					} else if (len == 0) {
						dead = 1;
						break;
					} else {
						if (errno == EINTR) {
							if (stop_requested)
								break;
							continue;
						}
						if (errno != EAGAIN)
							dead = 1;
						break;
					}
				}
			}

			if (dead) {
				close(fds[i].fd);
				fds[i] = fds[--n];
				i--;
			}
		}
		if (stop_requested)
			break;
		run_timers();
		now = now_ms();
		if (dirty && now - last_change_ms >= SAVE_DELAY_MS)
			save_settings();
		if (now - last_battery_ms >= battery_interval_ms) {
			last_battery_ms = now;
			check_battery();
		}
	}

	save_settings();
	close_mixers();
	for (i = 0; i < n; i++)
		close(fds[i].fd);
	fflush(stderr);
	return 0;
}
