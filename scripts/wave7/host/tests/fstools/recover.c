// SPDX-License-Identifier: GPL-2.0-only
#include "libfstools/common.h"

int main(void)
{
	char name[OVERLAY_NAME_SIZE];
	struct volume *v = volume_find(overlay_volume_name(name, sizeof(name)));

	if (!v || volume_init(v))
		return 1;
	/* Upstream mount_overlay returns -1 even after fopivot. The test
	 * observes the actual on-disk recovery and pivot boundary. */
	mount_overlay(v);
	return 0;
}
