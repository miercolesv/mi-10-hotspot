// SPDX-License-Identifier: GPL-2.0
/*
 * mi10-screen: show a text status screen on the phone's display.
 *
 * Draws into DRM/KMS dumb buffers and sets them on the panel's CRTC, the
 * same way Android recovery's minui draws on this kernel. No libdrm, no
 * GPU, no compositor.
 *
 *   mi10-screen [options] <command>
 *
 * Every interval it runs <command> (through /bin/sh) and shows its output,
 * word-wrapped. The environment variables COLS and ROWS tell the command
 * how much text fits. A line may start with a colour tag followed by a
 * space: @g green, @r red, @y yellow, @c cyan, @d dim, @w white (default).
 * The panel is only updated when the text changes.
 *
 * Keys: power toggles the screen; volume up/down wake it. Holding volume
 * down for HOLD_S seconds runs HOLD_CMD (reboot into LineageOS).
 *
 * Options:
 *   -i <s>   refresh interval in seconds (default 5)
 *   -s <n>   font scale; 8x16 glyphs become 8n x 16n pixels (default 3)
 *   -t <s>   blank after <s> seconds without a key press (0 = never, default)
 *   -b <pct> backlight brightness in percent of maximum (default 30)
 *   -o <f>   render once into a PPM image instead of the display (testing)
 *   -W/-H    image size for -o (default 1080x2340, the Mi 10 panel)
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#include <drm/drm.h>
#include <drm/drm_mode.h>

#include "font8x16.h"

#define MAX_TEXT	(64 * 1024)
#define MAX_INPUTS	16
/* margins: punch-hole camera at the top, curved edges left and right */
#define MARGIN_TOP	110
#define MARGIN_SIDE	48
#define MARGIN_BOTTOM	60

static int interval = 5, scale = 3, timeout_s = 0, brightness_pct = 30;
static const char *ppm_out;
static int img_w = 1080, img_h = 2340;
static volatile sig_atomic_t quit;

/* ---------- drawing ---------- */

struct canvas {
	uint8_t *px;
	int w, h, pitch;		/* pitch in bytes, 4 bytes per pixel */
};

static const uint32_t colours[] = {
	['w'] = 0xd8d8d8, ['g'] = 0x4cd964, ['r'] = 0xff5a52,
	['y'] = 0xffcc33, ['c'] = 0x5ac8fa, ['d'] = 0x8a8a8a,
};

static void fill(struct canvas *c, uint32_t rgb)
{
	for (int y = 0; y < c->h; y++) {
		uint32_t *row = (uint32_t *)(c->px + (size_t)y * c->pitch);
		for (int x = 0; x < c->w; x++)
			row[x] = rgb;
	}
}

static void glyph(struct canvas *c, int x0, int y0, unsigned char ch, uint32_t rgb)
{
	const unsigned char *g = &font8x16[ch * 16];
	for (int gy = 0; gy < 16; gy++)
		for (int gx = 0; gx < 8; gx++) {
			if (!(g[gy] & (0x80 >> gx)))
				continue;
			for (int sy = 0; sy < scale; sy++) {
				int y = y0 + gy * scale + sy;
				if (y < 0 || y >= c->h)
					continue;
				uint32_t *row = (uint32_t *)(c->px + (size_t)y * c->pitch);
				for (int sx = 0; sx < scale; sx++) {
					int x = x0 + gx * scale + sx;
					if (x >= 0 && x < c->w)
						row[x] = rgb;
				}
			}
		}
}

static int text_cols(int w) { return (w - 2 * MARGIN_SIDE) / (8 * scale); }
static int text_rows(int h) { return (h - MARGIN_TOP - MARGIN_BOTTOM) / (16 * scale); }

/* Render text: colour tags, word wrap at cols, clip at rows. */
static void render(struct canvas *c, const char *text)
{
	int cols = text_cols(c->w), rows = text_rows(c->h), row = 0;
	fill(c, 0x000000);	/* black: OLED pixels off */

	const char *p = text;
	while (*p && row < rows) {
		const char *eol = strchr(p, '\n');
		size_t len = eol ? (size_t)(eol - p) : strlen(p);
		uint32_t rgb = colours['w'];
		if (len >= 2 && p[0] == '@' && strchr("wgrycd", p[1]) && (len == 2 || p[2] == ' ')) {
			rgb = colours[(unsigned char)p[1]];
			p += len > 2 ? 3 : 2;
			len -= len > 2 ? 3 : 2;
		}
		do {	/* wrap this line into rows of `cols` characters */
			size_t n = len;
			if ((int)n > cols) {
				n = cols;
				for (size_t k = cols; k > (size_t)cols / 2; k--)
					if (p[k] == ' ') { n = k; break; }
			}
			for (size_t i = 0; i < n; i++)
				glyph(c, MARGIN_SIDE + (int)i * 8 * scale,
				      MARGIN_TOP + row * 16 * scale, (unsigned char)p[i], rgb);
			p += n;
			len -= n;
			while (len && *p == ' ') { p++; len--; }
			row++;
		} while (len && row < rows);
		p = eol ? eol + 1 : p + len;
	}
}

static char *run_command(const char *cmd, int cols, int rows)
{
	static char buf[MAX_TEXT];
	char env[16];
	snprintf(env, sizeof(env), "%d", cols);
	setenv("COLS", env, 1);
	snprintf(env, sizeof(env), "%d", rows);
	setenv("ROWS", env, 1);

	FILE *f = popen(cmd, "r");
	if (!f) {
		snprintf(buf, sizeof(buf), "@r cannot run %s: %s\n", cmd, strerror(errno));
		return buf;
	}
	size_t n = fread(buf, 1, sizeof(buf) - 1, f);
	buf[n] = 0;
	pclose(f);
	return buf;
}

/* ---------- DRM/KMS ---------- */

struct fb {
	uint32_t handle, id, pitch;
	uint64_t size;
	uint8_t *map;
};

static int drm = -1;
static uint32_t crtc_id, conn_id;
static struct drm_mode_modeinfo mode;
static struct fb fbs[2];
static int front;
static int screen_on;

static int xioctl(int fd, unsigned long req, void *arg)
{
	int r;
	do r = ioctl(fd, req, arg); while (r == -1 && (errno == EINTR || errno == EAGAIN));
	return r;
}

static int drm_setup(void)
{
	drm = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
	if (drm < 0) { perror("open /dev/dri/card0"); return -1; }
	ioctl(drm, DRM_IOCTL_SET_MASTER, 0);	/* first opener is master anyway */

	struct drm_mode_card_res res = {0};
	if (xioctl(drm, DRM_IOCTL_MODE_GETRESOURCES, &res)) { perror("GETRESOURCES"); return -1; }
	uint32_t *crtcs = calloc(res.count_crtcs + 1, 4), *conns = calloc(res.count_connectors + 1, 4);
	uint32_t *encs = calloc(res.count_encoders + 1, 4), *fbids = calloc(res.count_fbs + 1, 4);
	res.crtc_id_ptr = (uintptr_t)crtcs;
	res.connector_id_ptr = (uintptr_t)conns;
	res.encoder_id_ptr = (uintptr_t)encs;
	res.fb_id_ptr = (uintptr_t)fbids;
	if (xioctl(drm, DRM_IOCTL_MODE_GETRESOURCES, &res)) { perror("GETRESOURCES"); return -1; }

	/* pick a connected connector, preferring the built-in DSI panel */
	for (int pass = 0; pass < 2 && !conn_id; pass++)
		for (uint32_t i = 0; i < res.count_connectors && !conn_id; i++) {
			struct drm_mode_get_connector c = { .connector_id = conns[i] };
			if (xioctl(drm, DRM_IOCTL_MODE_GETCONNECTOR, &c))
				continue;
			if (c.connection != 1 || !c.count_modes)
				continue;
			if (pass == 0 && c.connector_type != DRM_MODE_CONNECTOR_DSI)
				continue;
			struct drm_mode_modeinfo *modes = calloc(c.count_modes, sizeof(*modes));
			uint32_t *cencs = calloc(c.count_encoders + 1, 4);
			uint32_t *props = calloc(c.count_props + 1, 4);
			uint64_t *pvals = calloc(c.count_props + 1, 8);
			c.modes_ptr = (uintptr_t)modes;
			c.encoders_ptr = (uintptr_t)cencs;
			c.props_ptr = (uintptr_t)props;
			c.prop_values_ptr = (uintptr_t)pvals;
			if (xioctl(drm, DRM_IOCTL_MODE_GETCONNECTOR, &c))
				continue;
			mode = modes[0];
			for (uint32_t m = 0; m < c.count_modes; m++)
				if (modes[m].type & DRM_MODE_TYPE_PREFERRED) { mode = modes[m]; break; }

			/* CRTC: the encoder's current one, else the first possible one */
			uint32_t enc_ids[64], n_enc = 0;
			if (c.encoder_id)
				enc_ids[n_enc++] = c.encoder_id;
			for (uint32_t e = 0; e < c.count_encoders && n_enc < 64; e++)
				enc_ids[n_enc++] = cencs[e];
			for (uint32_t e = 0; e < n_enc && !crtc_id; e++) {
				struct drm_mode_get_encoder enc = { .encoder_id = enc_ids[e] };
				if (xioctl(drm, DRM_IOCTL_MODE_GETENCODER, &enc))
					continue;
				if (enc.crtc_id) { crtc_id = enc.crtc_id; break; }
				for (uint32_t k = 0; k < res.count_crtcs; k++)
					if (enc.possible_crtcs & (1u << k)) { crtc_id = crtcs[k]; break; }
			}
			if (crtc_id)
				conn_id = c.connector_id;
		}
	if (!conn_id || !crtc_id) {
		fprintf(stderr, "no connected display/CRTC found\n");
		return -1;
	}
	fprintf(stderr, "display: connector %u, crtc %u, mode %s %ux%u@%u\n",
		conn_id, crtc_id, mode.name, mode.hdisplay, mode.vdisplay, mode.vrefresh);

	for (int i = 0; i < 2; i++) {
		struct drm_mode_create_dumb cd = { .width = mode.hdisplay, .height = mode.vdisplay, .bpp = 32 };
		if (xioctl(drm, DRM_IOCTL_MODE_CREATE_DUMB, &cd)) { perror("CREATE_DUMB"); return -1; }
		struct drm_mode_fb_cmd fb = { .width = cd.width, .height = cd.height, .pitch = cd.pitch,
					      .bpp = 32, .depth = 24, .handle = cd.handle };
		if (xioctl(drm, DRM_IOCTL_MODE_ADDFB, &fb)) { perror("ADDFB"); return -1; }
		struct drm_mode_map_dumb md = { .handle = cd.handle };
		if (xioctl(drm, DRM_IOCTL_MODE_MAP_DUMB, &md)) { perror("MAP_DUMB"); return -1; }
		void *map = mmap(NULL, cd.size, PROT_READ | PROT_WRITE, MAP_SHARED, drm, md.offset);
		if (map == MAP_FAILED) { perror("mmap"); return -1; }
		fbs[i] = (struct fb){ cd.handle, fb.fb_id, cd.pitch, cd.size, map };
	}
	return 0;
}

static int set_crtc(uint32_t fb_id)
{
	struct drm_mode_crtc sc = { .crtc_id = crtc_id };
	if (fb_id) {
		sc.fb_id = fb_id;
		sc.set_connectors_ptr = (uintptr_t)&conn_id;
		sc.count_connectors = 1;
		sc.mode = mode;
		sc.mode_valid = 1;
	}
	int r = xioctl(drm, DRM_IOCTL_MODE_SETCRTC, &sc);
	if (r)
		perror(fb_id ? "SETCRTC" : "SETCRTC (off)");
	return r;
}

/* ---------- backlight ---------- */

static void backlight(int pct)
{
	DIR *d = opendir("/sys/class/backlight");
	struct dirent *de;
	if (!d)
		return;
	while ((de = readdir(d))) {
		char path[300];
		long max = 0;
		if (de->d_name[0] == '.')
			continue;
		snprintf(path, sizeof(path), "/sys/class/backlight/%s/max_brightness", de->d_name);
		FILE *f = fopen(path, "r");
		if (f) { if (fscanf(f, "%ld", &max) != 1) max = 0; fclose(f); }
		if (max <= 0)
			continue;
		snprintf(path, sizeof(path), "/sys/class/backlight/%s/brightness", de->d_name);
		f = fopen(path, "w");
		if (f) { fprintf(f, "%ld\n", pct ? (max * pct + 99) / 100 : 0); fclose(f); }
	}
	closedir(d);
}

static void show(const char *text)
{
	struct fb *b = &fbs[!front];
	struct canvas c = { b->map, mode.hdisplay, mode.vdisplay, (int)b->pitch };
	render(&c, text);
	if (set_crtc(b->id) == 0)
		front = !front;
	if (!screen_on) {
		backlight(brightness_pct);
		screen_on = 1;
	}
}

static void screen_off(void)
{
	if (!screen_on)
		return;
	backlight(0);
	set_crtc(0);		/* disabling the CRTC powers the panel down */
	screen_on = 0;
}

/* ---------- keys ---------- */

static int inputs[MAX_INPUTS], n_inputs;

#define HOLD_S		5
#define HOLD_CMD	"/usr/sbin/mi10-boot-lineage"
static long long voldown_since;	/* ms (monotonic) when volume down went down; 0 = up */

static long long now_ms(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static void open_inputs(void)
{
	for (int i = 0; i < 32 && n_inputs < MAX_INPUTS; i++) {
		char path[32];
		snprintf(path, sizeof(path), "/dev/input/event%d", i);
		int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
		if (fd >= 0)
			inputs[n_inputs++] = fd;
	}
}

/* returns 1 = power pressed, 2 = other wake key, 0 = nothing */
static int read_keys(struct pollfd *pfd)
{
	int ret = 0;
	for (int i = 0; i < n_inputs; i++) {
		if (!(pfd[i].revents & POLLIN))
			continue;
		struct input_event ev[16];
		ssize_t n;
		while ((n = read(inputs[i], ev, sizeof(ev))) > 0)
			for (size_t k = 0; k < (size_t)n / sizeof(ev[0]); k++) {
				if (ev[k].type != EV_KEY)
					continue;
				if (ev[k].code == KEY_VOLUMEDOWN) {
					if (ev[k].value == 1)
						voldown_since = now_ms();
					else if (ev[k].value == 0)
						voldown_since = 0;
				}
				if (ev[k].value != 1)
					continue;
				if (ev[k].code == KEY_POWER)
					ret = 1;
				else if ((ev[k].code == KEY_VOLUMEUP || ev[k].code == KEY_VOLUMEDOWN) && !ret)
					ret = 2;
			}
	}
	return ret;
}

/* ---------- main ---------- */

static void on_signal(int sig) { (void)sig; quit = 1; }

static int write_ppm(const char *path, const char *text)
{
	struct canvas c = { calloc((size_t)img_w * img_h, 4), img_w, img_h, img_w * 4 };
	if (!c.px)
		return 1;
	render(&c, text);
	FILE *f = fopen(path, "wb");
	if (!f) { perror(path); return 1; }
	fprintf(f, "P6\n%d %d\n255\n", img_w, img_h);
	for (int i = 0; i < img_w * img_h; i++) {
		uint32_t p = ((uint32_t *)c.px)[i];
		unsigned char rgb[3] = { p >> 16, p >> 8, p };
		fwrite(rgb, 1, 3, f);
	}
	fclose(f);
	return 0;
}

int main(int argc, char **argv)
{
	int opt;
	while ((opt = getopt(argc, argv, "i:s:t:b:o:W:H:")) != -1) {
		switch (opt) {
		case 'i': interval = atoi(optarg); break;
		case 's': scale = atoi(optarg); break;
		case 't': timeout_s = atoi(optarg); break;
		case 'b': brightness_pct = atoi(optarg); break;
		case 'o': ppm_out = optarg; break;
		case 'W': img_w = atoi(optarg); break;
		case 'H': img_h = atoi(optarg); break;
		default:
			fprintf(stderr, "usage: %s [-i s] [-s n] [-t s] [-b pct] [-o file.ppm -W w -H h] command\n", argv[0]);
			return 2;
		}
	}
	if (optind != argc - 1 || interval < 1 || scale < 1 || brightness_pct < 1 || brightness_pct > 100) {
		fprintf(stderr, "usage: %s [-i s] [-s n] [-t s] [-b pct] [-o file.ppm -W w -H h] command\n", argv[0]);
		return 2;
	}
	const char *cmd = argv[optind];

	if (ppm_out)
		return write_ppm(ppm_out, run_command(cmd, text_cols(img_w), text_rows(img_h)));

	signal(SIGTERM, on_signal);
	signal(SIGINT, on_signal);
	signal(SIGPIPE, SIG_IGN);
	if (drm_setup())
		return 1;
	open_inputs();

	static char last[MAX_TEXT];
	time_t last_key = time(NULL);
	int force = 1;
	struct pollfd pfd[MAX_INPUTS];

	while (!quit) {
		if (screen_on || force) {
			const char *text = run_command(cmd, text_cols(mode.hdisplay), text_rows(mode.vdisplay));
			if (force || strcmp(text, last)) {
				strncpy(last, text, sizeof(last) - 1);
				show(text);
			}
			force = 0;
		}
		if (screen_on && timeout_s > 0 && time(NULL) - last_key >= timeout_s)
			screen_off();

		for (int i = 0; i < n_inputs; i++)
			pfd[i] = (struct pollfd){ .fd = inputs[i], .events = POLLIN };
		/* while blanked, sleep until a key press: no periodic wake-ups */
		int wait = screen_on ? interval * 1000 : -1;
		if (voldown_since) {
			long long left = voldown_since + HOLD_S * 1000 - now_ms();
			wait = left < 0 ? 0 : (wait < 0 || left < wait ? (int)left : wait);
		}
		int r = poll(pfd, n_inputs, wait);
		if (r > 0) {
			int k = read_keys(pfd);
			if (k)
				last_key = time(NULL);
			if (k == 1 && screen_on)
				screen_off();
			else if (k && !screen_on)
				force = 1;
		} else if (r < 0 && errno != EINTR) {
			sleep(interval);
		}
		if (voldown_since && now_ms() - voldown_since >= HOLD_S * 1000) {
			voldown_since = 0;
			show("@y Rebooting into LineageOS...");
			if (system(HOLD_CMD " >/dev/null 2>&1 &") != 0)
				force = 1;
		}
	}
	screen_off();
	return 0;
}
