// SPDX-License-Identifier: GPL-2.0
/*
 * LD_PRELOAD stand-in for the esoc and subsys char devices, for testing
 * mi10-mdm on a PC (see test.py). It follows drivers/esoc/esoc_dev.c and
 * esoc-mdm-drv.c of the device kernel:
 *  - open(/dev/subsys_esoc0) queues ESOC_REQ_IMG (ESOC_PWR_ON) and blocks
 *    until the boot is confirmed (ESOC_BOOT_DONE) or failed (ESOC_BOOT_FAIL,
 *    ESOC_IMG_XFER_FAIL -> -EIO);
 *  - ESOC_WAIT_FOR_REQ returns sizeof(u32) == 4 on success, like the kernel;
 *  - ESOC_GET_STATUS reports MDM2AP_STATUS high once images are done.
 * Environment: SHIM_SAHARA_FD = fd connected to the simulated modem (the
 * SAHARA channel exists only if set).
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define ESOC_CODE		0xCC
#define ESOC_WAIT_FOR_REQ	_IOR(ESOC_CODE, 2, unsigned int)
#define ESOC_NOTIFY		_IOW(ESOC_CODE, 3, unsigned int)
#define ESOC_GET_STATUS		_IOR(ESOC_CODE, 4, unsigned int)
#define ESOC_REG_REQ_ENG	_IO(ESOC_CODE, 7)
#define ESOC_SET_BOOT_FAIL_ACT	_IOW(ESOC_CODE, 10, unsigned int)

static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t cv = PTHREAD_COND_INITIALIZER;
static int esoc_fd = -1, req_pending, pon_state, status;	/* pon: 0 wait, 1 ok, -1 fail */

static int (*real_open)(const char *, int, ...);
static int (*real_ioctl)(int, unsigned long, ...);
static int (*real_access)(const char *, int);

static void init(void)
{
	if (!real_open) {
		real_open = dlsym(RTLD_NEXT, "open");
		real_ioctl = dlsym(RTLD_NEXT, "ioctl");
		real_access = dlsym(RTLD_NEXT, "access");
	}
}

static int ends(const char *s, const char *suffix)
{
	size_t a = strlen(s), b = strlen(suffix);

	return a >= b && !strcmp(s + a - b, suffix);
}

static int shim_open(const char *path, int flags, mode_t mode)
{
	init();
	if (!strcmp(path, "/dev/kmsg"))
		return real_open("/dev/null", O_WRONLY);
	if (ends(path, "/esoc-0"))
		return esoc_fd = real_open("/dev/null", O_RDWR);
	if (ends(path, "_pipe_2") && getenv("SHIM_SAHARA_FD"))
		return dup(atoi(getenv("SHIM_SAHARA_FD")));
	if (ends(path, "/subsys_esoc0")) {
		int ok;

		pthread_mutex_lock(&mu);
		req_pending = 1;		/* ESOC_PWR_ON queues ESOC_REQ_IMG */
		pthread_cond_broadcast(&cv);
		while (!pon_state)
			pthread_cond_wait(&cv, &mu);
		ok = pon_state > 0;
		pthread_mutex_unlock(&mu);
		if (!ok) {
			errno = EIO;
			return -1;
		}
		return real_open("/dev/null", O_RDONLY);
	}
	return real_open(path, flags, mode);
}

int open(const char *path, int flags, ...)
{
	va_list ap;
	mode_t mode;

	va_start(ap, flags);
	mode = va_arg(ap, int);
	va_end(ap);
	return shim_open(path, flags, mode);
}

int open64(const char *path, int flags, ...)
{
	va_list ap;
	mode_t mode;

	va_start(ap, flags);
	mode = va_arg(ap, int);
	va_end(ap);
	return shim_open(path, flags, mode);
}

/* what open() becomes with _FORTIFY_SOURCE */
int __open_2(const char *path, int flags)
{
	return shim_open(path, flags, 0);
}

int __open64_2(const char *path, int flags)
{
	return shim_open(path, flags, 0);
}

int access(const char *path, int m)
{
	init();
	if (!strncmp(path, "/sys/class/mhi_uci/", 19)) {
		if (ends(path, "_pipe_2") && getenv("SHIM_SAHARA_FD"))
			return 0;
		errno = ENOENT;
		return -1;
	}
	return real_access(path, m);
}

int ioctl(int fd, unsigned long req, ...)
{
	unsigned int *arg;
	va_list ap;
	int ret = 0;

	va_start(ap, req);
	arg = va_arg(ap, unsigned int *);
	va_end(ap);
	init();
	if (fd != esoc_fd || esoc_fd < 0)
		return real_ioctl(fd, req, arg);

	pthread_mutex_lock(&mu);
	switch (req) {
	case ESOC_REG_REQ_ENG:
	case ESOC_SET_BOOT_FAIL_ACT:
		break;
	case ESOC_WAIT_FOR_REQ:
		while (!req_pending)
			pthread_cond_wait(&cv, &mu);
		req_pending = 0;
		*arg = 1;		/* ESOC_REQ_IMG */
		ret = sizeof(*arg);	/* what the kernel returns */
		break;
	case ESOC_NOTIFY:
		fprintf(stderr, "shim: notify %u\n", *arg);
		if (*arg == 1)			/* IMG_XFER_DONE: AMSS raises status */
			status = 1;
		else if (*arg == 2)		/* BOOT_DONE */
			pon_state = 1;
		else if (*arg == 3 || *arg == 5)	/* BOOT_FAIL, IMG_XFER_FAIL */
			pon_state = -1;
		pthread_cond_broadcast(&cv);
		break;
	case ESOC_GET_STATUS:
		*arg = status;
		break;
	default:
		errno = EINVAL;
		ret = -1;
	}
	pthread_mutex_unlock(&mu);
	return ret;
}
