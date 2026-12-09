// SPDX-License-Identifier: GPL-2.0-only
#include "libfstools/libfstools.h"

int main(void)
{
	/* Real fstools creates upper/work and moves the staged archive into
	 * upper before the intercepted overlay mount/pivot boundary. */
	return fopivot("/tmp/overlay", "/rom");
}
