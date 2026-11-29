/* SPDX-License-Identifier: MIT */
/* Bounded deterministic byte witness for a connected Wi-Fi lab client. */
#define _POSIX_C_SOURCE 200809L
#include <arpa/inet.h>
#include <errno.h>
#include <inttypes.h>
#include <netdb.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

static void fail(const char *msg)
{
	fprintf(stderr, "%s: %s\n", msg, strerror(errno));
	exit(EXIT_FAILURE);
}

static uint8_t pattern(uint64_t pos)
{
	uint64_t x = pos + UINT64_C(0x9e3779b97f4a7c15);

	x = (x ^ (x >> 30)) * UINT64_C(0xbf58476d1ce4e5b9);
	x = (x ^ (x >> 27)) * UINT64_C(0x94d049bb133111eb);
	return (uint8_t)(x ^ (x >> 31));
}

static unsigned long number(const char *s, unsigned long max)
{
	char *end;
	unsigned long n;

	errno = 0;
	n = strtoul(s, &end, 10);
	if (errno || !*s || *end || !n || n > max) {
		errno = EINVAL;
		fail("invalid numeric argument");
	}
	return n;
}

static bool same_address(const struct sockaddr_storage *a, const struct addrinfo *b)
{
	if (a->ss_family != b->ai_family)
		return false;
	if (a->ss_family == AF_INET) {
		const struct sockaddr_in *x = (const void *)a, *y = (const void *)b->ai_addr;
		return x->sin_addr.s_addr == y->sin_addr.s_addr;
	}
	if (a->ss_family == AF_INET6) {
		const struct sockaddr_in6 *x = (const void *)a, *y = (const void *)b->ai_addr;
		return !memcmp(&x->sin6_addr, &y->sin6_addr, sizeof(x->sin6_addr));
	}
	return false;
}

static void receive_payload(int fd, uint64_t len)
{
	uint8_t buf[65536], ack[8];
	uint64_t off = 0;
	struct timeval timeout = { .tv_sec = 10 };

	if (setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) ||
	    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout)))
		fail("socket timeout");
	while (off < len) {
		size_t want = len - off < sizeof(buf) ? (size_t)(len - off) : sizeof(buf);
		ssize_t n = recv(fd, buf, want, 0);

		if (n < 0 && errno == EINTR)
			continue;
		if (n <= 0) {
			if (!n)
				errno = EPIPE;
			fail("premature EOF");
		}
		for (ssize_t i = 0; i < n; i++) {
			if (buf[i] != pattern(off + (uint64_t)i)) {
				fprintf(stderr, "payload mismatch at %" PRIu64 "\n", off + (uint64_t)i);
				exit(EXIT_FAILURE);
			}
		}
		off += (uint64_t)n;
	}
	if (recv(fd, buf, 1, 0) != 0) {
		errno = EPROTO;
		fail("missing EOF or excess data");
	}
	for (unsigned i = 0; i < sizeof(ack); i++)
		ack[i] = (uint8_t)(len >> (56 - 8 * i));
	for (size_t sent = 0; sent < sizeof(ack);) {
		ssize_t n = send(fd, ack + sent, sizeof(ack) - sent, MSG_NOSIGNAL);

		if (n < 0 && errno == EINTR)
			continue;
		if (n <= 0)
			fail("acknowledgement send");
		sent += (size_t)n;
	}
	if (shutdown(fd, SHUT_WR))
		fail("shutdown");
}

int main(int argc, char **argv)
{
	struct addrinfo hints = { .ai_family = AF_UNSPEC, .ai_socktype = SOCK_STREAM,
				  .ai_flags = AI_NUMERICHOST | AI_NUMERICSERV };
	struct addrinfo *local, *peer;
	unsigned long len, count;
	int fd, one = 1;

	if (argc != 6) {
		fprintf(stderr, "usage: tso-payload-peer LOCAL PORT PEER BYTES COUNT\n");
		return EXIT_FAILURE;
	}
	len = number(argv[4], 32 * 1024 * 1024);
	count = number(argv[5], 16);
	if (getaddrinfo(argv[1], argv[2], &hints, &local) ||
	    getaddrinfo(argv[3], NULL, &hints, &peer) ||
	    local->ai_family != peer->ai_family) {
		errno = EINVAL;
		fail("address");
	}
	fd = socket(local->ai_family, local->ai_socktype, local->ai_protocol);
	if (fd < 0 || setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one)))
		fail("listener");
	if (local->ai_family == AF_INET6 &&
	    setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &one, sizeof(one)))
		fail("IPv6 listener");
	if (bind(fd, local->ai_addr, local->ai_addrlen) || listen(fd, 1))
		fail("bind/listen");
	puts("READY");
	fflush(stdout);
	for (unsigned long i = 0; i < count; i++) {
		struct sockaddr_storage source;
		socklen_t size = sizeof(source);
		int client = accept(fd, (void *)&source, &size);

		if (client < 0)
			fail("accept");
		if (!same_address(&source, peer)) {
			errno = EACCES;
			fail("unexpected peer");
		}
		receive_payload(client, len);
		if (close(client))
			fail("close");
		printf("PASS bytes=%lu\n", len);
		fflush(stdout);
	}
	freeaddrinfo(local);
	freeaddrinfo(peer);
	close(fd);
	return EXIT_SUCCESS;
}
