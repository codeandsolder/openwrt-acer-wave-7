// SPDX-License-Identifier: GPL-2.0-only
/* Test-only device/mount boundaries. The production library performs actual
 * reset traversal and recovery against the isolated fixture filesystem. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <errno.h>
#include <stdarg.h>
#include <fcntl.h>
#include <unistd.h>
#include "libfstools/common.h"

static void die(const char *what)
{
	fprintf(stderr, "fixture: %s\n", what);
	exit(90);
}

static void record(const char *event)
{
	FILE *f = fopen("events", "a");
	if (!f || fprintf(f, "%s\n", event) < 0 || fclose(f))
		die("cannot record boundary");
}

static char *read_fixture(const char *path, char *out, size_t len)
{
	FILE *f = fopen(path, "r");
	if (!f)
		return NULL;
	if (!fgets(out, len, f)) {
		fclose(f);
		return NULL;
	}
	fclose(f);
	out[strcspn(out, "\n")] = '\0';
	return out;
}

/* The actual library is linked with -Bsymbolic-functions. Redirect
 * the OS input, not its internal command-line parsing function. */
int open(const char *path, int flags, ...)
{
	int (*real)(const char *, int, ...) = dlsym(RTLD_NEXT, "open");
	mode_t mode = 0;

	if (!real)
		die("missing real open");
	if (!strcmp(path, "/proc/cmdline"))
		path = "cmdline";
	if (!strcmp(path, "fixture-volume") && (flags & O_ACCMODE) != O_RDONLY) {
		record("raw-volume");
		errno = EPERM;
		return -1;
	}
	if (flags & O_CREAT) {
		va_list ap;
		va_start(ap, flags);
		mode = va_arg(ap, int);
		va_end(ap);
	}
	return real(path, flags, mode);
}

static int init_fixture(struct volume *v)
{
	v->blk = "fixture-volume";
	v->type = UBIVOLUME;
	return 0;
}

static int identify_fixture(struct volume *v)
{
	(void)v;
	return FS_UBIFS;
}

struct volume *volume_find(char *name)
{
	static struct driver driver = {
		.init = init_fixture,
		.identify = identify_fixture,
	};
	static struct volume vol = { .drv = &driver };
	char expected[128];

	record(name);
	if (!read_fixture("volume", expected, sizeof(expected)) ||
	    strcmp(name, expected))
		return NULL;
	return &vol;
}

int find_filesystem(char *fs)
{
	(void)fs;
	return 0;
}

char *find_mount_point(char *block, int root_only)
{
	char path[128];

	(void)root_only;
	if (strcmp(block, "fixture-volume"))
		die("unexpected block device");
	if (!read_fixture("mountpoint", path, sizeof(path)) || !path[0])
		return NULL;
	return strdup(path);
}

char *find_mount(char *mp)
{
	static char root[128];

	if (strcmp(mp, "/"))
		die("unexpected root lookup");
	return read_fixture("root-mount", root, sizeof(root));
}

static const char *fixture_overlay(const char *path)
{
	if (!strcmp(path, "/overlay") || !strcmp(path, "/tmp/overlay"))
		return "overlay";
	die("unexpected overlay path");
	return NULL;
}


int fs_state_set(const char *dir, enum fs_state state)
{
	int (*real)(const char *, enum fs_state) =
		dlsym(RTLD_NEXT, "fs_state_set");
	if (!real)
		die("missing real state writer");
	return real(fixture_overlay(dir), state);
}

void overlay_delete(const char *dir, bool keep_sysupgrade, bool keep_installation)
{
	void (*real)(const char *, bool, bool) =
		dlsym(RTLD_NEXT, "overlay_delete");
	if (!real)
		die("missing real delete implementation");
	record("delete");
	real(fixture_overlay(dir), keep_sysupgrade, keep_installation);
}

int mount(const char *source, const char *target, const char *fs,
	  unsigned long flags, const void *data)
{
	static bool recovering;

	(void)flags; (void)data;
	if (source && fs && !strcmp(source, "fixture-volume") &&
	    !strcmp(target, "/tmp/overlay") && !strcmp(fs, "ubifs")) {
		recovering = true;
		record("mounted-fixture");
		return 0;
	}
	/* mount_overlay has completed recovery by its next mount. The
	 * private mount namespace already exposes the actual fixture. */
	if (recovering) {
		record("recovery-complete");
		_exit(0);
	}
	if (!strcmp(target, "/")) {
		record("remount");
		return 0;
	}
	die("unexpected mount boundary");
	return -1;
}

int mkdir(const char *path, mode_t mode)
{
	int (*real)(const char *, mode_t) = dlsym(RTLD_NEXT, "mkdir");
	if (!real)
		die("missing mkdir");
	if (!strcmp(path, "/tmp/overlay")) {
		/* The test supplies an existing filesystem to recover. */
		record("mount-directory");
		return 0;
	}
	return real(path, mode);
}


int reboot(int command)
{
	(void)command;
	die("unexpected reboot");
	return -1;
}
