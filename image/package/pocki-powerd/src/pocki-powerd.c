/*
 * pocki-powerd: the hardware keys, sleep/dimming and battery for Pockimusi.
 *
 *   Power key, short tap    sleep (s2idle "freeze", backlight & amp off;
 *   (< 0.5 s)               30 min RTC wakealarm cleanly powers off if idle)
 *   Power key, held         save and turn off: SIGTERM to LÖVE (Pockimusi
 *   for 0.5 s               saves on quit), wait up to 5 s, then PID 1 powers off
 *   Volume +/-              the level of whatever is playing: the speaker,
 *                           3.5 mm headphones (both ALSA "Line Out") or a USB
 *                           sound card. Each output keeps its own level.
 *   Menu + volume +/-       screen brightness (5% steps <=30%, 10% above)
 *   60 s idle               auto-dim screen to 10% (restores on any key)
 *   Battery <= 3 %, not     same as the power key
 *   charging
 *
 *   Headphones in/out       speaker off/on (ALSA "Speaker" pin switch)
 *   USB audio hotplug       watched via Linux inotify on /dev/snd (0 idle poll)
 *
 * Volume and brightness repeat while held (in software if the kernel doesn't
 * auto-repeat), and every change is written to /run/pocki-osd for Pockimusi's
 * on-screen pop-up: seq, kind (volume|brightness), value, max, muted, output
 * (speaker|headphones|usb). Plugging headphones in or out pops up the new level.
 *
 * Battery history: a line in <data>/logs/battery.csv every 5 minutes and at
 * every change (see log_battery), which the web updater graphs.
 *
 * SIGUSR1 (pocki-usbd's POWEROFF and REBOOT) turns off like the power key; with
 * /run/pocki-reboot there, PID 1 restarts the device instead.
 *
 * Levels are kept in <data>/conf/system.txt and restored at start:
 *   volume=22                    speaker
 *   volume_headphones=12         3.5 mm jack (the jack can't tell headphones
 *                                apart: it only reports in/out)
 *   volume_usb_0d8c_0014=15      one line per USB sound card, by USB vendor
 *                                and product ID, most recently used first
 *   brightness=45
 * Headphones that have no saved level yet start at HEADPHONE_FIRST_VOL, so a
 * loud speaker setting never goes straight into someone's ears.
 * Reads the input devices without grabbing them, so Pockimusi still sees
 * every button. Usage: pocki-powerd <data dir>
 *
 * On shutdown it saves, asks LÖVE to quit and exits once LÖVE is gone; PID 1
 * (pocki-init) then unmounts the data partition and turns the power off.
 *
 * pocki-powerd --since-power-on prints the seconds since the SoC came out of
 * reset (the arm64 system counter, which the bootloaders don't reset), for
 * boot timing that includes the bootloaders.
 *
 * pocki-powerd --held <key code> exits 0 if that key (e.g. 314, BTN_SELECT) is
 * held down right now on any input device, else 1. pocki-init uses it for
 * Select at power-on (USB-drive mode).
 *
 * pocki-powerd --power-on-hold <ms> sets how long the power key must be held
 * to turn the device on (128, 512, 1000 or 2000) and prints the old and new
 * setting. See power_on_hold().
 */
#define _GNU_SOURCE
#include <alsa/asoundlib.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/i2c.h>
#include <linux/i2c-dev.h>
#include <linux/input.h>
#include <linux/reboot.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define MAX_DEV 18
#define BACKLIGHT "/sys/class/backlight/backlight"
#define BATTERY "/sys/class/power_supply/battery"
#define VOL_CTL "Line Out"
#define VOL_MAX 31          /* "Line Out Playback Volume" steps */
#define LOW_BATTERY 3       /* percent */
#define SPK_CTL "Speaker"   /* speaker pin switch, off while headphones are in */

#define IDLE_DIM_MS 60000LL         /* auto-dim backlight after 60 s idle */
#define IDLE_DIM_BRIGHTNESS 10      /* percent while dimmed */
#define SLEEP_AUTO_OFF_SEC 1800LL   /* auto-poweroff after 30 min in s2idle */
#define BATTERY_POLL_MS 30000LL     /* battery check cadence */
#define BATTERY_LOG_MS 300000LL     /* battery history: a line at least this often */
#define BATTERY_LOG_MAX (128 * 1024) /* bytes; a longer file loses its older half */
#define LOG_PERSIST_MS 60000LL      /* copy changed live logs to the card */
#define SAVE_DEBOUNCE_MS 3000LL     /* coalesce rapid vol/brightness writes */
#define USB_SETTLE_MS 1000LL        /* follow-up scan after /dev/snd event */
#define HEADPHONE_FIRST_VOL 12      /* new headphones: -28.5 dB, shown as 39% */
#define MAX_USB_LEVELS 16           /* USB sound cards remembered */

static const char *data_dir = "/mnt/POCKIMUSI";
/* Volume per output, 0..VOL_MAX. The level the keys change is the one of
 * the output that is playing: a USB card if one is plugged in (Pockimusi
 * plays through it), else the jack if headphones are in, else the speaker. */
static int vol_speaker = 24;
static int vol_jack = HEADPHONE_FIRST_VOL;
struct usb_level {
	char id[16];   /* "0d8c_0014": USB vendor_product, from /proc/asound/cardN/usbid */
	int vol;
};
static struct usb_level usb_levels[MAX_USB_LEVELS];  /* most recent first; [0] is
                                                       * the plugged-in card's */
static int n_usb_levels;
static int headphones_in;    /* 3.5 mm jack switch */
static int started;          /* past start-up: output changes show the pop-up */
static int brightness = 45;  /* percent (default 45% for handheld battery) */
static int menu_down;
static int dirty;
static int dimmed;
static int sleep_requested;
static int hp_fd = -1;       /* Headphone Jack input fd, for resume re-check */
static int snd_inotify_fd = -1;
static snd_mixer_t *mixer;
static snd_mixer_t *usb_mixer;   /* a USB sound card's mixer, or NULL */
static int usb_card = -1;        /* its card number */
static unsigned osd_seq;

/* hold-to-repeat for the volume keys, power hold, idle dimming & timers */
#define REPEAT_DELAY_MS 400
#define REPEAT_RATE_MS 100
#define POWER_HOLD_MS 500
static int held_key;                 /* KEY_VOLUMEUP/DOWN being held, or 0 */
static long long held_next;          /* when the next software repeat is due */
static int kernel_repeats;           /* the kernel sent value=2: no software repeat */
static long long power_down_at;      /* when the power key went down, or 0 */
static long long last_activity_ms;   /* last key/input event (for 60 s auto-dim) */
static long long woke_at_ms;         /* last s2idle resume (debounce bouncy power wake) */
static long long last_change_ms;     /* last vol/brightness change (for save debounce) */
static long long last_battery_ms;    /* last battery check */
static long long last_log_copy_ms;   /* last copy of /run/logs to the card */
static long long started_ms;         /* when this daemon started */
static long long usb_settle_at;      /* deferred USB card re-check, or 0 */

static long long now_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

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

static long long boottime_sec(void)
{
	struct timespec ts;
	if (clock_gettime(CLOCK_BOOTTIME, &ts) == 0)
		return (long long)ts.tv_sec;
	return (long long)time(NULL);
}

static long long read_ll(const char *path, long long fallback)
{
	char buf[48];
	int fd = open(path, O_RDONLY | O_CLOEXEC), n;
	if (fd < 0)
		return fallback;
	n = read(fd, buf, sizeof(buf) - 1);
	close(fd);
	if (n <= 0)
		return fallback;
	buf[n] = 0;
	return strtoll(buf, NULL, 10);
}

static int write_str(const char *path, const char *s)
{
	int fd = open(path, O_WRONLY | O_CLOEXEC);
	size_t len = strlen(s);
	ssize_t n;
	if (fd < 0)
		return -1;
	n = write(fd, s, len);
	close(fd);
	return n == (ssize_t)len ? 0 : -1;
}

static int write_ll(const char *path, long long v)
{
	char buf[48];
	snprintf(buf, sizeof(buf), "%lld\n", v);
	return write_str(path, buf);
}

static void write_int(const char *path, int v)
{
	write_ll(path, v);
}

static snd_mixer_elem_t *mixer_elem(const char *name)
{
	snd_mixer_selem_id_t *sid;
	if (!mixer) {
		if (snd_mixer_open(&mixer, 0) < 0)
			return NULL;
		if (snd_mixer_attach(mixer, "hw:0") < 0 ||
		    snd_mixer_selem_register(mixer, NULL, NULL) < 0 ||
		    snd_mixer_load(mixer) < 0) {
			snd_mixer_close(mixer);
			mixer = NULL;
			return NULL;
		}
	}
	snd_mixer_selem_id_alloca(&sid);
	snd_mixer_selem_id_set_index(sid, 0);
	snd_mixer_selem_id_set_name(sid, name);
	return snd_mixer_find_selem(mixer, sid);
}

static void apply_usb_volume(void);
static void announce_output(void);

/* Unmute DAC / Speaker / Line Out and set DAC to 100% directly via libasound,
 * avoiding 4 boot-time amixer forks in pocki-init. */
static void init_codec_mixer(void)
{
	static const char *const unmute_ctls[] = { "DAC", SPK_CTL, VOL_CTL };
	snd_mixer_elem_t *e;
	long lo, hi;
	size_t i;
	for (i = 0; i < sizeof(unmute_ctls) / sizeof(unmute_ctls[0]); i++) {
		e = mixer_elem(unmute_ctls[i]);
		if (e && snd_mixer_selem_has_playback_switch(e))
			snd_mixer_selem_set_playback_switch_all(e, 1);
	}
	e = mixer_elem("DAC");
	if (e && snd_mixer_selem_has_playback_volume(e) &&
	    snd_mixer_selem_get_playback_volume_range(e, &lo, &hi) == 0) {
		snd_mixer_selem_set_playback_volume_all(e, hi);
	}
}

/* "Line Out" drives both the speaker amp and the jack, so the codec gets the
 * level of whichever of those two is in use */
static int codec_level(void)
{
	return headphones_in ? vol_jack : vol_speaker;
}

/* The level of the output that is playing (what the keys change) */
static int *active_level(void)
{
	if (usb_card >= 0 && n_usb_levels > 0)
		return &usb_levels[0].vol;
	return headphones_in ? &vol_jack : &vol_speaker;
}

static const char *active_output(void)
{
	if (usb_card >= 0)
		return "usb";
	return headphones_in ? "headphones" : "speaker";
}

static void apply_volume(void)
{
	snd_mixer_elem_t *e = mixer_elem(VOL_CTL);
	int v = codec_level();
	if (e) {
		snd_mixer_selem_set_playback_volume_all(e, v);
		if (snd_mixer_selem_has_playback_switch(e))
			snd_mixer_selem_set_playback_switch_all(e, v > 0);
	}
	apply_usb_volume();
}

/* Make id the most recent USB card (usb_levels[0]), adding it at
 * HEADPHONE_FIRST_VOL the first time it is seen; the oldest drops off */
static void use_usb_level(const char *id, int vol_if_new)
{
	struct usb_level found;
	int i;
	for (i = 0; i < n_usb_levels; i++)
		if (strcmp(usb_levels[i].id, id) == 0)
			break;
	if (i < n_usb_levels) {
		found = usb_levels[i];
	} else {
		snprintf(found.id, sizeof(found.id), "%s", id);
		found.vol = vol_if_new;
		if (n_usb_levels < MAX_USB_LEVELS)
			n_usb_levels++;
		i = n_usb_levels - 1;
	}
	memmove(&usb_levels[1], &usb_levels[0], (size_t)i * sizeof(usb_levels[0]));
	usb_levels[0] = found;
}

/* "0d8c:0014" from /proc/asound/cardN/usbid -> "0d8c_0014" (a key the
 * settings file and the updater page both accept) */
static void read_usb_id(int card, char *out, size_t len)
{
	char path[64], raw[32];
	size_t i, o = 0;
	snprintf(path, sizeof(path), "/proc/asound/card%d/usbid", card);
	read_str(path, raw, sizeof(raw));
	for (i = 0; raw[i] && o + 1 < len; i++) {
		char ch = raw[i];
		if (ch >= 'A' && ch <= 'F')
			ch = (char)(ch - 'A' + 'a');
		if ((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))
			out[o++] = ch;
		else if (ch == ':')
			out[o++] = '_';
	}
	out[o] = 0;
	if (!o)
		snprintf(out, len, "unknown");
}

/* The first USB sound card (USB-C headphones/adapter), or -1. Pockimusi
 * plays through it when there is one (POCKIDSP_PREFER_USB). */
static int find_usb_card(void)
{
	char path[64];
	int c;
	for (c = 0; c < 8; c++) {
		snprintf(path, sizeof(path), "/proc/asound/card%d/usbid", c);
		if (access(path, F_OK) == 0)
			return c;
	}
	return -1;
}

/* Its playback volume: the first control with its own playback volume
 * ("PCM", "Headset", "Headphone"...); skips "Sidetone" (mic monitoring) */
static snd_mixer_elem_t *usb_volume_elem(void)
{
	snd_mixer_elem_t *e;
	if (!usb_mixer)
		return NULL;
	for (e = snd_mixer_first_elem(usb_mixer); e; e = snd_mixer_elem_next(e)) {
		if (!snd_mixer_selem_is_active(e) ||
		    !snd_mixer_selem_has_playback_volume(e) ||
		    snd_mixer_selem_has_common_volume(e) ||
		    strstr(snd_mixer_selem_get_name(e), "Sidetone"))
			continue;
		return e;
	}
	return NULL;
}

/* Same curve as the codec's Line Out: 1.5 dB a step, top step 0 dB */
static void apply_usb_volume(void)
{
	snd_mixer_elem_t *e = usb_volume_elem();
	long lo, hi;
	int has_sw, volume;
	if (!e || n_usb_levels == 0)
		return;
	volume = usb_levels[0].vol;
	has_sw = snd_mixer_selem_has_playback_switch(e);
	if (volume == 0 && !has_sw &&
	    snd_mixer_selem_get_playback_volume_range(e, &lo, &hi) == 0) {
		snd_mixer_selem_set_playback_volume_all(e, lo);
	} else if (snd_mixer_selem_set_playback_dB_all(e, (long)(volume - VOL_MAX) * 150, -1) < 0 &&
	    snd_mixer_selem_get_playback_volume_range(e, &lo, &hi) == 0) {
		snd_mixer_selem_set_playback_volume_all(e, lo + (hi - lo) * volume / VOL_MAX);
	}
	if (has_sw)
		snd_mixer_selem_set_playback_switch_all(e, volume > 0);
}

/* Called often: notices a USB card coming and going, and sets its level */
static void check_usb_card(void)
{
	char name[16], id[16];
	int c = find_usb_card();
	if (c >= 0) {
		read_usb_id(c, id, sizeof(id));
		if (c == usb_card && n_usb_levels > 0 && strcmp(usb_levels[0].id, id) == 0)
			return;
	} else if (c == usb_card) {
		return;
	}
	if (usb_mixer) {
		snd_mixer_close(usb_mixer);
		usb_mixer = NULL;
	}
	usb_card = c;
	if (c < 0) {
		fprintf(stderr, "pocki-powerd: USB sound card gone\n");
		announce_output();
		return;
	}
	snprintf(name, sizeof(name), "hw:%d", c);
	if (snd_mixer_open(&usb_mixer, 0) < 0) {
		usb_card = -1;
		return;
	}
	if (snd_mixer_attach(usb_mixer, name) < 0 ||
	    snd_mixer_selem_register(usb_mixer, NULL, NULL) < 0 ||
	    snd_mixer_load(usb_mixer) < 0) {
		snd_mixer_close(usb_mixer);
		usb_mixer = NULL;
		usb_card = -1;   /* try again next time (the card may still be settling) */
		return;
	}
	if (n_usb_levels == 0 || strcmp(usb_levels[0].id, id) != 0) {
		use_usb_level(id, HEADPHONE_FIRST_VOL);
		dirty = 1;              /* remember it, most recent first */
		last_change_ms = now_ms();
	}
	fprintf(stderr, "pocki-powerd: USB sound card %d (%s), volume control '%s'\n", c, id,
		usb_volume_elem() ? snd_mixer_selem_get_name(usb_volume_elem()) : "(none)");
	apply_usb_volume();
	announce_output();
}

static void set_speaker_enabled(int enabled)
{
	snd_mixer_elem_t *e = mixer_elem(SPK_CTL);
	if (e && snd_mixer_selem_has_playback_switch(e))
		snd_mixer_selem_set_playback_switch_all(e, enabled ? 1 : 0);
}

static void set_switch(const char *name, int on)
{
	snd_mixer_elem_t *e = mixer_elem(name);
	if (e && snd_mixer_selem_has_playback_switch(e))
		snd_mixer_selem_set_playback_switch_all(e, on ? 1 : 0);
}

static int read_headphones_inserted(int fd);

/* Mute (1) the whole codec path for sleep, or (0) put it back as it was:
 * DAC on, Line Out on unless the volume is 0, Speaker off while headphones
 * are in. */
static void set_codec_muted(int muted)
{
	if (muted) {
		set_switch("DAC", 0);
		set_switch(VOL_CTL, 0);
		set_switch(SPK_CTL, 0);
		return;
	}
	set_switch("DAC", 1);
	headphones_in = read_headphones_inserted(hp_fd);   /* may have changed asleep */
	apply_volume();
	set_speaker_enabled(!headphones_in);
}

/* Headphones in: turn the "Speaker" pin off. The codec then drops the
 * amplifier's PA GPIO and the sound goes to the jack (kernel patch 40003
 * keeps the jack's supply, cldo1, on; without it the jack went silent).
 * Line Out moves to the jack's own level first, so the speaker's level
 * never reaches the headphones. */
static void apply_speaker(int headphones)
{
	int changed = headphones != headphones_in;
	fprintf(stderr, "pocki-powerd: headphones %s\n", headphones ? "in" : "out");
	headphones_in = headphones;
	apply_volume();
	set_speaker_enabled(!headphones);
	if (changed && usb_card < 0)
		announce_output();
}

/* Pockimusi polls this to show its volume/brightness pop-up */
static void write_osd(const char *kind, int value, int max, int muted)
{
	char buf[160];
	int fd, n;
	n = snprintf(buf, sizeof(buf), "seq=%u\nkind=%s\nvalue=%d\nmax=%d\nmuted=%d\noutput=%s\n",
		     osd_seq, kind, value, max, muted, active_output());
	fd = open("/run/pocki-osd.tmp", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd < 0)
		return;
	if (write(fd, buf, n) != n) { /* the next change writes it again */ }
	close(fd);
	rename("/run/pocki-osd.tmp", "/run/pocki-osd");
}

/* The output changed (headphones or a USB card in or out): log it and, once
 * running, pop up its level so the change of loudness is no surprise */
static void announce_output(void)
{
	int v = *active_level();
	fprintf(stderr, "pocki-powerd: output %s, volume %d/%d\n", active_output(), v, VOL_MAX);
	if (!started)
		return;
	osd_seq++;
	write_osd("volume", v, VOL_MAX, v == 0);
}

static void apply_brightness_level(int pct)
{
	int max = read_int(BACKLIGHT "/max_brightness", 0);
	if (max > 0)
		write_int(BACKLIGHT "/brightness", max * pct / 100);
}

static void apply_brightness(void)
{
	apply_brightness_level(brightness);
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
		char id[16];
		int v;
		if (sscanf(line, "volume=%d", &v) == 1 && v >= 0 && v <= VOL_MAX)
			vol_speaker = v;
		else if (sscanf(line, "volume_headphones=%d", &v) == 1 && v >= 0 && v <= VOL_MAX)
			vol_jack = v;
		else if (sscanf(line, "volume_usb_%15[0-9a-z_]=%d", id, &v) == 2 &&
			 v >= 0 && v <= VOL_MAX && n_usb_levels < MAX_USB_LEVELS) {
			snprintf(usb_levels[n_usb_levels].id, sizeof(usb_levels[0].id), "%s", id);
			usb_levels[n_usb_levels].vol = v;
			n_usb_levels++;
		} else if (sscanf(line, "brightness=%d", &v) == 1 && v >= 5 && v <= 100)
			brightness = v;
	}
	fclose(f);
}

static void save_settings(void)
{
	char path[512], tmp[520];
	FILE *f;
	int i;
	if (!dirty)
		return;
	settings_path(path, sizeof(path));
	snprintf(tmp, sizeof(tmp), "%s.tmp", path);
	f = fopen(tmp, "w");
	if (!f)
		return;
	fprintf(f, "volume=%d\nvolume_headphones=%d\n", vol_speaker, vol_jack);
	for (i = 0; i < n_usb_levels; i++)
		fprintf(f, "volume_usb_%s=%d\n", usb_levels[i].id, usb_levels[i].vol);
	fprintf(f, "brightness=%d\n", brightness);
	fflush(f);
	fsync(fileno(f));
	fclose(f);
	rename(tmp, path);
	dirty = 0;
}

static pid_t find_proc(const char *name)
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
		if (strcmp(comm, name) == 0) {
			found = pid;
			break;
		}
	}
	closedir(d);
	return found;
}

static pid_t find_love(void)
{
	return find_proc("love");
}

/* One line of battery history, straight onto the card (the kernel writes it
 * out with the rest within a minute):
 *
 *   time,uptime,percent,mV,mA,status,event
 *
 * time is Unix time by the device's clock, uptime counts seconds including
 * sleep, status is the kernel's (Charging, Discharging, Full, Not charging),
 * event is boot, sample, sleep, wake or off. mA is empty if there's no gauge
 * for it. Not a .txt, so pocki-init doesn't move it aside at every start. */
static int logged_pct = -1;
static char logged_status[32];
static long long logged_ms;

static void log_battery(const char *event)
{
	char path[512], status[32], ma[16] = "";
	int pct = read_int(BATTERY "/capacity", -1);
	long long uv = read_ll(BATTERY "/voltage_now", 0);
	long long ua = read_ll(BATTERY "/current_now", LLONG_MIN);
	FILE *f;
	if (pct < 0)
		return;
	read_str(BATTERY "/status", status, sizeof(status));
	if (ua != LLONG_MIN)
		snprintf(ma, sizeof(ma), "%d", (int)(ua / 1000));
	snprintf(path, sizeof(path), "%s/logs/battery.csv", data_dir);
	f = fopen(path, "ae");
	if (!f)
		return;
	fprintf(f, "%lld,%lld,%d,%lld,%s,%s,%s\n", (long long)time(NULL), boottime_sec(),
		pct, uv / 1000, ma, status, event);
	fclose(f);
	logged_pct = pct;
	snprintf(logged_status, sizeof(logged_status), "%s", status);
	logged_ms = now_ms();
}

/* Keep the newer half of a history that has grown too long (about a month of
 * all-day use) */
static void trim_battery_log(void)
{
	char path[512], tmp[520], *buf, *start;
	struct stat st;
	size_t n;
	FILE *f;
	snprintf(path, sizeof(path), "%s/logs/battery.csv", data_dir);
	if (stat(path, &st) != 0 || st.st_size <= BATTERY_LOG_MAX)
		return;
	buf = malloc(BATTERY_LOG_MAX / 2 + 1);
	f = fopen(path, "re");
	if (!buf || !f || fseek(f, -(BATTERY_LOG_MAX / 2), SEEK_END) != 0) {
		if (f)
			fclose(f);
		free(buf);
		return;
	}
	n = fread(buf, 1, BATTERY_LOG_MAX / 2, f);
	fclose(f);
	buf[n] = 0;
	start = strchr(buf, '\n');   /* the first line is probably cut */
	snprintf(tmp, sizeof(tmp), "%s.tmp", path);
	f = start ? fopen(tmp, "we") : NULL;
	if (f) {
		int ok = fputs(start + 1, f) >= 0;
		ok &= fflush(f) == 0 && fsync(fileno(f)) == 0;
		ok &= fclose(f) == 0;
		if (!ok || rename(tmp, path) != 0)
			unlink(tmp);
	}
	free(buf);
}

/* With every battery check; the first one is right at power-on, where it would
 * only hold up the launch */
static void battery_history(void)
{
	char status[32];
	if (!logged_ms) {
		if (now_ms() - started_ms < BATTERY_POLL_MS / 2)
			return;
		trim_battery_log();
		log_battery("boot");
		return;
	}
	read_str(BATTERY "/status", status, sizeof(status));
	if (now_ms() - logged_ms >= BATTERY_LOG_MS || strcmp(status, logged_status) != 0 ||
	    read_int(BATTERY "/capacity", -1) != logged_pct)
		log_battery("sample");
}

/* Live logs sit in tmpfs (/run/logs, see pocki-init). Copy them to the data
 * partition (only the files that changed since the last copy) and fsync them,
 * so a hard freeze or a hang in sleep still leaves the last minute of logs on
 * the card instead of losing the whole session. Best effort. */
static void copy_live_logs(void)
{
	char src[320], dst[320], buf[4096];
	DIR *d = opendir("/run/logs");
	struct dirent *e;
	if (!d || !data_dir || !*data_dir) {
		if (d)
			closedir(d);
		return;
	}
	while ((e = readdir(d))) {
		struct stat ss, ds;
		int in, out;
		ssize_t r;
		if (e->d_name[0] == '.' ||
		    strcmp(e->d_name, "perf-live.txt") == 0 ||
		    strcmp(e->d_name, "perf-live-prev.txt") == 0)
			continue;
		snprintf(src, sizeof(src), "/run/logs/%s", e->d_name);
		snprintf(dst, sizeof(dst), "%s/logs/%s", data_dir, e->d_name);
		if (stat(src, &ss) != 0 || !S_ISREG(ss.st_mode))
			continue;
		if (stat(dst, &ds) == 0 && ds.st_size == ss.st_size &&
		    ds.st_mtime >= ss.st_mtime)
			continue;   /* unchanged since the last copy */
		in = open(src, O_RDONLY | O_CLOEXEC);
		if (in < 0)
			continue;
		out = open(dst, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
		if (out >= 0) {
			while ((r = read(in, buf, sizeof(buf))) > 0)
				if (write(out, buf, (size_t)r) != r)
					break;
			fsync(out);
			close(out);
		}
		close(in);
	}
	closedir(d);
}

static void shutdown_now(const char *why)
{
	pid_t love, usbd;
	int i, fd;
	fprintf(stderr, "pocki-powerd: %s, turning off\n", why);
	/* tell PID 1 to turn off once LÖVE is gone, not to treat it as a crash */
	fd = open("/run/poweroff", O_WRONLY | O_CREAT | O_CLOEXEC, 0644);
	if (fd >= 0)
		close(fd);
	save_settings();
	log_battery("off");
	/* If the web updater is mid-COMMIT, wait for /run/pocki-hold to clear
	 * before stopping daemons or cutting power. */
	for (i = 0; i < 300 && access("/run/pocki-hold", F_OK) == 0; i++)
		usleep(100000);
	love = find_love();
	if (love <= 0) {
		/* Brief grace pause in case pocki-init is mid-restart or already
		 * handling /run/poweroff. */
		usleep(500000);
		love = find_love();
	}
	if (love <= 0) {
		/* Nothing for PID 1 to wait on: stop pocki-usbd directly, release
		 * our own log FDs on data_dir, cleanly unmount FAT32, and power off. */
		usbd = find_proc("pocki-usbd");
		if (usbd > 0) {
			kill(usbd, SIGTERM);
			for (i = 0; i < 10 && kill(usbd, 0) == 0; i++)
				usleep(50000);
			if (kill(usbd, 0) == 0) {
				kill(usbd, SIGKILL);
				usleep(50000);
			}
		}
		if (chdir("/") != 0) { /* best effort */ }
		fd = open("/dev/null", O_RDWR);
		if (fd >= 0) {
			dup2(fd, STDOUT_FILENO);
			dup2(fd, STDERR_FILENO);
			if (fd > STDERR_FILENO)
				close(fd);
		}
		copy_live_logs();
		sync();
		if (data_dir && *data_dir) {
			if (umount(data_dir) != 0)
				mount(NULL, data_dir, NULL, MS_REMOUNT | MS_RDONLY, NULL);
		}
		reboot(access("/run/pocki-reboot", F_OK) == 0 ? LINUX_REBOOT_CMD_RESTART
							      : LINUX_REBOOT_CMD_POWER_OFF);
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

static void check_battery(void)
{
	char status[32];
	int cap = read_int(BATTERY "/capacity", 100);
	if (cap > LOW_BATTERY)
		return;
	read_str(BATTERY "/status", status, sizeof(status));
	if (strcmp(status, "Charging") != 0 && strcmp(status, "Full") != 0 && !external_power())
		shutdown_now("battery low");
}

static int read_headphones_inserted(int fd)
{
	unsigned long sw[(SW_MAX + 8 * sizeof(long)) / (8 * sizeof(long))] = { 0 };
	if (fd < 0)
		return 0;
	if (ioctl(fd, EVIOCGSW(sizeof(sw)), sw) < 0)
		return 0;
	return (sw[SW_HEADPHONE_INSERT / (8 * sizeof(long))] >>
		(SW_HEADPHONE_INSERT % (8 * sizeof(long)))) & 1;
}

/* Prefer Allwinner SoC RTC (rtc1) which has a direct wakeup IRQ; fall back to rtc0 */
static int find_wake_rtc(char *dir, size_t len)
{
	static const char *const devs[] = { "/sys/class/rtc/rtc1", "/sys/class/rtc/rtc0" };
	char probe[96];
	size_t i;
	for (i = 0; i < sizeof(devs) / sizeof(devs[0]); i++) {
		snprintf(probe, sizeof(probe), "%s/wakealarm", devs[i]);
		if (access(probe, W_OK) == 0) {
			snprintf(dir, len, "%s", devs[i]);
			return 1;
		}
	}
	return 0;
}

/* Short Power tap: enter s2idle ("freeze") with backlight & amp off, waking on
 * next Power tap (patch 20157 suppresses the wake key press) or cleanly powering
 * off after SLEEP_AUTO_OFF_SEC via RTC wakealarm if left unattended on battery. */
static void enter_sleep(void)
{
	char rtc_dir[64], alarm_path[96], epoch_path[96];
	int alarm_set = 0;
	long long t_before, t_after;

	if (access("/run/pocki-hold", F_OK) == 0) {
		fprintf(stderr, "pocki-powerd: updater busy, skipping sleep\n");
		return;
	}
	/* Screen off and sound muted first, before anything that can take time
	 * (the sync below, then the kernel freezing tasks). Once the audio thread
	 * is frozen the codec's DMA keeps replaying the last buffer until the
	 * device suspends, which was a loud buzz for about half a second, and the
	 * app's frozen last frame stayed on screen meanwhile. Muting the DAC and
	 * Line Out silences the jack too, not only the speaker. */
	apply_brightness_level(0);
	set_codec_muted(1);
	fprintf(stderr, "pocki-powerd: entering s2idle sleep\n");
	fflush(stderr);
	save_settings();
	log_battery("sleep");
	copy_live_logs();   /* a hang in sleep or resume still leaves these */
	sync();
	write_str("/sys/power/pm_async", "0\n");

	for (;;) {
		alarm_set = 0;
		if (find_wake_rtc(rtc_dir, sizeof(rtc_dir))) {
			snprintf(epoch_path, sizeof(epoch_path), "%s/since_epoch", rtc_dir);
			snprintf(alarm_path, sizeof(alarm_path), "%s/wakealarm", rtc_dir);
			long long now_rtc = read_ll(epoch_path, -1);
			if (now_rtc >= 0) {
				write_ll(alarm_path, 0);
				if (write_ll(alarm_path, now_rtc + SLEEP_AUTO_OFF_SEC) == 0)
					alarm_set = 1;
			}
		}

		t_before = boottime_sec();
		if (write_str("/sys/power/state", "freeze\n") < 0)
			fprintf(stderr, "pocki-powerd: freeze failed: %s\n", strerror(errno));
		t_after = boottime_sec();

		if (alarm_set)
			write_ll(alarm_path, 0);

		/* Woken by the user (or the freeze failed): resume normally */
		if (!alarm_set || (t_after - t_before) < (SLEEP_AUTO_OFF_SEC - 10))
			break;
		/* Woken by the 30 min alarm: power off on battery; on a charger the
		 * user never woke it, so go straight back to sleep instead of leaving
		 * the screen on until it is unplugged */
		if (!external_power())
			shutdown_now("sleep timeout");
		fprintf(stderr, "pocki-powerd: sleep alarm on external power, sleeping again\n");
	}

	log_battery("wake");
	fprintf(stderr, "pocki-powerd: woke after %lld s\n", t_after - t_before);
	fflush(stderr);
	last_log_copy_ms = 0;   /* copy on the next loop, with the wake line */
	dimmed = 0;
	sleep_requested = 0;
	power_down_at = 0;
	held_key = 0;
	last_activity_ms = now_ms();
	woke_at_ms = last_activity_ms;
	apply_brightness();
	set_codec_muted(0);
	check_usb_card();
}

static void note_activity(void)
{
	last_activity_ms = now_ms();
	if (dimmed) {
		dimmed = 0;
		apply_brightness();
	}
}

static void step_volume_or_brightness(int up)
{
	osd_seq++;
	if (menu_down) {
		int step = (brightness < 30 || (!up && brightness == 30)) ? 5 : 10;
		brightness += up ? step : -step;
		if (brightness < 5) brightness = 5;
		if (brightness > 100) brightness = 100;
		dimmed = 0;
		apply_brightness();
		write_osd("brightness", brightness, 100, 0);
	} else {
		int *volume = active_level();
		*volume += up ? 1 : -1;
		if (*volume < 0) *volume = 0;
		if (*volume > VOL_MAX) *volume = VOL_MAX;
		apply_volume();
		write_osd("volume", *volume, VOL_MAX, *volume == 0);
	}
	dirty = 1;
	last_change_ms = now_ms();
}

static void on_key(int code, int value)
{
	if (value != 0)
		note_activity();
	switch (code) {
	case BTN_MODE:
		menu_down = value != 0;
		break;
	case KEY_POWER:
		if (value == 1) {
			power_down_at = now_ms();
		} else if (value == 0) {
			long long now = now_ms();
			if (power_down_at && (now - power_down_at) < POWER_HOLD_MS &&
			    (!woke_at_ms || (now - woke_at_ms) >= 500))
				sleep_requested = 1;
			power_down_at = 0;
		}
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

/* ms until the next timed event (repeat, power hold, save, USB settle, idle dim, battery) */
static int next_timeout(void)
{
	long long now = now_ms(), due = last_battery_ms + BATTERY_POLL_MS;
	if (held_key && !kernel_repeats && held_next < due)
		due = held_next;
	if (power_down_at && power_down_at + POWER_HOLD_MS < due)
		due = power_down_at + POWER_HOLD_MS;
	if (usb_settle_at && usb_settle_at < due)
		due = usb_settle_at;
	if (dirty && last_change_ms + SAVE_DEBOUNCE_MS < due)
		due = last_change_ms + SAVE_DEBOUNCE_MS;
	if (!dimmed && brightness > IDLE_DIM_BRIGHTNESS && last_activity_ms + IDLE_DIM_MS < due)
		due = last_activity_ms + IDLE_DIM_MS;
	if (last_log_copy_ms + LOG_PERSIST_MS < due)
		due = last_log_copy_ms + LOG_PERSIST_MS;
	if (snd_inotify_fd < 0 && now + 1000 < due)
		due = now + 1000; /* fallback if /dev/snd inotify unavailable */
	return due > now ? (int)(due - now) : 0;
}

static volatile sig_atomic_t off_requested;

static void on_sigusr1(int sig)
{
	(void)sig;
	off_requested = 1;
}

static void run_timers(void)
{
	long long now = now_ms();
	if (off_requested)
		shutdown_now("asked over USB");
	if (power_down_at && now - power_down_at >= POWER_HOLD_MS)
		shutdown_now("power key");
	if (sleep_requested) {
		sleep_requested = 0;
		enter_sleep();
		return;
	}
	if (held_key && !kernel_repeats && now >= held_next) {
		held_next = now + REPEAT_RATE_MS;
		step_volume_or_brightness(held_key == KEY_VOLUMEUP);
	}
	if (usb_settle_at && now >= usb_settle_at) {
		usb_settle_at = 0;
		check_usb_card();
	}
	if (!dimmed && brightness > IDLE_DIM_BRIGHTNESS && (now - last_activity_ms) >= IDLE_DIM_MS) {
		dimmed = 1;
		apply_brightness_level(IDLE_DIM_BRIGHTNESS);
	}
	if (dirty && (now - last_change_ms) >= SAVE_DEBOUNCE_MS)
		save_settings();
	if ((now - last_battery_ms) >= BATTERY_POLL_MS) {
		last_battery_ms = now;
		check_battery();
		battery_history();
	}
	if ((now - last_log_copy_ms) >= LOG_PERSIST_MS) {
		last_log_copy_ms = now;
		copy_live_logs();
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

/* The AXP717's REG 26H bits 1:0 (ONLEVEL): how long the power key is held
 * before the PMIC turns the device on. Its datasheet's default is 1 s, spent
 * before anything else can start. The PMIC keeps the register while it is
 * powered by the battery, switched off or not, so one write covers every later
 * power-on, whichever card is in. Linux has no driver for it (axp20x-pek's
 * "startup" is another chip's register), hence the I2C access from here. */
#define AXP717_KEY_REG 0x26
static int axp717_open(int *addr)
{
	DIR *d = opendir("/sys/bus/i2c/devices");
	struct dirent *e;
	int fd = -1;

	while (d && fd < 0 && (e = readdir(d))) {
		char path[320], compat[32] = "";
		int bus;
		FILE *f;
		if (sscanf(e->d_name, "%d-%x", &bus, (unsigned int *)addr) != 2)
			continue;
		snprintf(path, sizeof(path), "/sys/bus/i2c/devices/%s/of_node/compatible", e->d_name);
		f = fopen(path, "r");
		if (!f)
			continue;
		if (fread(compat, 1, sizeof(compat) - 1, f) > 0 && strcmp(compat, "x-powers,axp717") == 0) {
			snprintf(path, sizeof(path), "/dev/i2c-%d", bus);
			fd = open(path, O_RDWR | O_CLOEXEC);
		}
		fclose(f);
	}
	if (d)
		closedir(d);
	return fd;
}

static int axp717_read(int fd, int addr, unsigned char reg, unsigned char *val)
{
	struct i2c_msg m[2] = {
		{ .addr = addr, .len = 1, .buf = &reg },
		{ .addr = addr, .flags = I2C_M_RD, .len = 1, .buf = val },
	};
	struct i2c_rdwr_ioctl_data x = { m, 2 };
	return ioctl(fd, I2C_RDWR, &x) == 2 ? 0 : -1;
}

static int power_on_hold(int ms)
{
	static const int levels[4] = { 128, 512, 1000, 2000 };
	unsigned char old, now, buf[2];
	struct i2c_msg m = { .len = 2, .buf = buf };
	struct i2c_rdwr_ioctl_data x = { &m, 1 };
	int addr = 0, fd, i;

	for (i = 0; i < 4 && levels[i] != ms; i++)
		;
	if (i == 4) {
		fprintf(stderr, "power-on hold: 128, 512, 1000 or 2000, not %d\n", ms);
		return 2;
	}
	fd = axp717_open(&addr);
	if (fd < 0 || axp717_read(fd, addr, AXP717_KEY_REG, &old) != 0) {
		fprintf(stderr, "power-on hold: no AXP717 to ask\n");
		return 1;
	}
	now = old;
	if ((old & 3) != i) {
		buf[0] = AXP717_KEY_REG;
		buf[1] = (old & ~3) | i;
		m.addr = addr;
		if (ioctl(fd, I2C_RDWR, &x) != 1 || axp717_read(fd, addr, AXP717_KEY_REG, &now) != 0) {
			fprintf(stderr, "power-on hold: write failed: %s\n", strerror(errno));
			return 1;
		}
	}
	printf("power-on hold: was %d ms, now %d ms (reg 26h %02x -> %02x)\n",
	       levels[old & 3], levels[now & 3], old, now);
	close(fd);
	return (now & 3) == i ? 0 : 1;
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
	int snd_idx = -1;
	sigset_t block, waiting;
	DIR *d;
	struct dirent *e;

	if (argc > 1 && strcmp(argv[1], "--since-power-on") == 0)
		return print_since_power_on();
	if (argc > 2 && strcmp(argv[1], "--power-on-hold") == 0)
		return power_on_hold(atoi(argv[2]));
	if (argc > 2 && strcmp(argv[1], "--held") == 0)
		return key_held(atoi(argv[2])) ? 0 : 1;
	if (argc > 1)
		data_dir = argv[1];
	signal(SIGCHLD, SIG_DFL);
	/* only let SIGUSR1 in while waiting in ppoll(), so it can't slip in just
	 * before the wait and go unnoticed until the next timer */
	signal(SIGUSR1, on_sigusr1);
	sigemptyset(&block);
	sigaddset(&block, SIGUSR1);
	sigprocmask(SIG_BLOCK, &block, &waiting);
	sigdelset(&waiting, SIGUSR1);

	started_ms = last_activity_ms = now_ms();
	last_battery_ms = last_activity_ms - BATTERY_POLL_MS;
	/* first copy 20 s in, once pocki-init has written boot.txt */
	last_log_copy_ms = last_activity_ms - LOG_PERSIST_MS + 20000;
	init_codec_mixer();
	load_settings();
	apply_brightness();

	d = opendir("/dev/input");
	while (d && (e = readdir(d)) && n < MAX_DEV - 1) {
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
			hp_fd = fd;
			apply_speaker(read_headphones_inserted(fd));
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
	if (hp_fd < 0)
		apply_volume();

	/* Watch /dev/snd via inotify for event-driven USB audio card hotplug */
	snd_inotify_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
	if (snd_inotify_fd >= 0) {
		if (inotify_add_watch(snd_inotify_fd, "/dev/snd", IN_CREATE | IN_DELETE) >= 0 && n < MAX_DEV) {
			snd_idx = n;
			fds[n].fd = snd_inotify_fd;
			fds[n].events = POLLIN;
			n++;
		} else {
			close(snd_inotify_fd);
			snd_inotify_fd = -1;
		}
	}
	check_usb_card();
	started = 1;

	for (;;) {
		int ms = next_timeout();
		struct timespec ts = { ms / 1000, (ms % 1000) * 1000000L };
		int r = ppoll(fds, n, &ts, &waiting);
		if (r < 0 && errno != EINTR)
			break;
		for (i = 0; r > 0 && i < n; i++) {
			if (!(fds[i].revents & POLLIN))
				continue;
			if (i == snd_idx) {
				char ibuf[512];
				while (read(snd_inotify_fd, ibuf, sizeof(ibuf)) > 0) { /* drain */ }
				check_usb_card();
				usb_settle_at = now_ms() + USB_SETTLE_MS;
				continue;
			}
			struct input_event ev[16];
			ssize_t len;
			while ((len = read(fds[i].fd, ev, sizeof(ev))) > 0) {
				int k;
				for (k = 0; k < (int)(len / sizeof(ev[0])); k++) {
					if (ev[k].type == EV_SW && ev[k].code == SW_HEADPHONE_INSERT)
						apply_speaker(ev[k].value != 0);
					else if (ev[k].type == EV_KEY)
						on_key(ev[k].code, ev[k].value);
					else if (ev[k].type == EV_ABS)
						note_activity();
				}
			}
		}
		if (snd_inotify_fd < 0)
			check_usb_card();
		run_timers();
	}
	return 0;
}
