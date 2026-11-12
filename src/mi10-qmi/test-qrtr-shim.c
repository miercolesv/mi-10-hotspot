// SPDX-License-Identifier: GPL-2.0
/*
 * LD_PRELOAD stand-in for an AF_QIPCRTR socket, for testing mi10-qmi on a
 * PC (see test.py): a name service and a modem in one.
 *   SHIM_SERVERS="service:node:port,..."  what a lookup returns
 *   SHIM_REPLIES=FILE  lines "service msg TLV-HEX": the reply to a request;
 *                      a request without a line gets no reply
 *   SHIM_AFTER="service msg indication-msg TLV-HEX"  after replying to that
 *                      request, also send this indication
 * Each request is also logged to stderr as "shim: req SVC MSG TLV-HEX".
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/qrtr.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

struct msg { uint8_t buf[4096]; size_t len; unsigned int node, port; };
static struct msg q[256];
static int qh, qt, fake = -1;

static void push(const void *b, size_t len, unsigned int node, unsigned int port)
{
	struct msg *m = &q[qt++ % 256];

	memcpy(m->buf, b, len);
	m->len = len;
	m->node = node;
	m->port = port;
}

int socket(int domain, int type, int proto)
{
	static int (*real)(int, int, int);

	if (!real)
		real = dlsym(RTLD_NEXT, "socket");
	if (domain != AF_QIPCRTR)
		return real(domain, type, proto);
	return fake = open("/dev/null", O_RDWR);
}

int getsockname(int fd, struct sockaddr *sa, socklen_t *len)
{
	struct sockaddr_qrtr *sq = (void *)sa;

	if (fd != fake)
		return -1;
	*sq = (struct sockaddr_qrtr){ .sq_family = AF_QIPCRTR, .sq_node = 1, .sq_port = 0x4000 };
	*len = sizeof(*sq);
	return 0;
}

static unsigned int service_at(unsigned int node, unsigned int port)
{
	char *s = getenv("SHIM_SERVERS"), *p;
	unsigned int sv, n, pt;

	for (p = s; p && *p; p = strchr(p, ',') ? strchr(p, ',') + 1 : NULL)
		if (sscanf(p, "%u:%u:%u", &sv, &n, &pt) == 3 && n == node && pt == port)
			return sv;
	return 0;
}

ssize_t sendto(int fd, const void *b, size_t len, int flags, const struct sockaddr *sa, socklen_t sl)
{
	const struct sockaddr_qrtr *to = (const void *)sa;
	const uint8_t *p = b;

	(void)flags; (void)sl;
	if (fd != fake) {
		errno = EBADF;
		return -1;
	}
	if (to->sq_port == QRTR_PORT_CTRL) {	/* NEW_LOOKUP */
		uint32_t want = ((const uint32_t *)b)[1], pkt[5] = { 4 };
		char *s = getenv("SHIM_SERVERS"), *c;
		unsigned int sv, n, pt;

		for (c = s; c && *c; c = strchr(c, ',') ? strchr(c, ',') + 1 : NULL) {
			if (sscanf(c, "%u:%u:%u", &sv, &n, &pt) != 3 || (want && want != sv))
				continue;
			pkt[1] = sv; pkt[2] = 1; pkt[3] = n; pkt[4] = pt;
			push(pkt, sizeof(pkt), 1, QRTR_PORT_CTRL);
		}
		memset(pkt + 1, 0, 16);
		push(pkt, sizeof(pkt), 1, QRTR_PORT_CTRL);
		return len;
	} else {
		unsigned int svc = service_at(to->sq_node, to->sq_port);
		unsigned int msg = p[3] | p[4] << 8, s2, m2;
		char line[4200], hex[4100];
		FILE *f = fopen(getenv("SHIM_REPLIES"), "r");

		fprintf(stderr, "shim: req %u 0x%04x ", svc, msg);
		for (size_t i = 7; i < len; i++)
			fprintf(stderr, "%02x", p[i]);
		fprintf(stderr, "\n");
		while (f && fgets(line, sizeof(line), f)) {
			uint8_t r[2100] = { 2, p[1], p[2], p[3], p[4] };
			size_t n = 0;

			hex[0] = 0;
			if (sscanf(line, "%u %i %4095s", &s2, &m2, hex) < 2 || s2 != svc || m2 != msg)
				continue;
			for (char *h = hex; h[0] && h[1]; h += 2) {
				unsigned int x;

				sscanf(h, "%2x", &x);
				r[7 + n++] = x;
			}
			r[5] = n;
			r[6] = n >> 8;
			push(r, 7 + n, to->sq_node, to->sq_port);
			if (getenv("SHIM_AFTER")) {
				unsigned int as, am, im;
				uint8_t ind[1024] = { 4, 0, 0 };
				size_t k = 0;

				hex[0] = 0;
				if (sscanf(getenv("SHIM_AFTER"), "%u %i %i %1000s", &as, &am, &im, hex) >= 3 &&
				    as == svc && (unsigned int)am == msg) {
					for (char *h = hex; h[0] && h[1]; h += 2) {
						unsigned int x;

						sscanf(h, "%2x", &x);
						ind[7 + k++] = x;
					}
					ind[3] = im;
					ind[4] = im >> 8;
					ind[5] = k;
					ind[6] = k >> 8;
					push(ind, 7 + k, to->sq_node, to->sq_port);
				}
			}
			break;
		}
		if (f)
			fclose(f);
	}
	return len;
}

ssize_t recvfrom(int fd, void *b, size_t len, int flags, struct sockaddr *sa, socklen_t *sl)
{
	struct sockaddr_qrtr *from = (void *)sa;
	struct msg *m;

	(void)flags;
	if (fd != fake || qh == qt) {
		errno = EAGAIN;
		return -1;
	}
	m = &q[qh++ % 256];
	if (len > m->len)
		len = m->len;
	memcpy(b, m->buf, len);
	*from = (struct sockaddr_qrtr){ .sq_family = AF_QIPCRTR, .sq_node = m->node, .sq_port = m->port };
	*sl = sizeof(*from);
	return len;
}

int poll(struct pollfd *fds, nfds_t n, int ms)
{
	static int (*real)(struct pollfd *, nfds_t, int);

	if (!real)
		real = dlsym(RTLD_NEXT, "poll");
	if (n != 1 || fds[0].fd != fake)
		return real(fds, n, ms);
	if (qh != qt) {
		fds[0].revents = POLLIN;
		return 1;
	}
	usleep((ms > 20 ? 20 : ms) * 1000);
	return 0;
}
