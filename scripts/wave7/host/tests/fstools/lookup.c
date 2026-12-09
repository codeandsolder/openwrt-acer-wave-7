// SPDX-License-Identifier: GPL-2.0-only
#include "libfstools/common.h"

int main(int argc, char **argv)
{
	char *source;

	if (argc != 3)
		return 2;
	source = find_mount(argv[1]);
	return !source || strcmp(source, argv[2]);
}
