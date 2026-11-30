/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Bracket BOOTTIME with MONOTONIC, retaining the narrowest of 16 reads. */
#define _GNU_SOURCE
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>

static int read_ns(clockid_t clock, uint64_t *value)
{
	struct timespec ts;
	if (clock_gettime(clock, &ts) || ts.tv_sec < 0 ||
	    ts.tv_nsec < 0 || ts.tv_nsec >= 1000000000L ||
	    (uint64_t)ts.tv_sec > UINT64_MAX / UINT64_C(1000000000) - 1)
		return -1;
	*value = (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
	return 0;
}

int main(void)
{
	uint64_t best = UINT64_MAX, before = 0, boot = 0, after = 0;
	for (unsigned i = 0; i < 16; ++i) {
		uint64_t a, b, c;
		if (read_ns(CLOCK_MONOTONIC, &a) || read_ns(CLOCK_BOOTTIME, &b) ||
		    read_ns(CLOCK_MONOTONIC, &c) || c < a || b < a)
			return 1;
		if (c - a < best) {
			best = c - a;
			before = a;
			boot = b;
			after = c;
		}
	}
	if (best > UINT64_C(1000000))
		return 1;
	printf("mono_before_ns=%" PRIu64 " boot_ns=%" PRIu64 " mono_after_ns=%" PRIu64 "\n",
	       before, boot, after);
	return 0;
}
