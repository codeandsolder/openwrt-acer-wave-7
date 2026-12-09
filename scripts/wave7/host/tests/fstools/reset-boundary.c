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

/* Redirect only the kernel/device interface. Keep real volume discovery,
 * mount table parsing, file-state handling and recursive reset traversal. */
static const char *fixture_path(const char *path)
{
	if (!strncmp(path, "/sys/class/ubi", 14) &&
	    (path[14] == '/' || !path[14]))
		return path + 1;
	if (!strcmp(path, "/proc/cmdline") ||
	    !strcmp(path, "/proc/mounts") ||
	    !strcmp(path, "/proc/self/mountinfo") ||
	    !strcmp(path, "/proc/filesystems") ||
	    !strcmp(path, "/proc/mtd") ||
	    !strncmp(path, "/dev/", 5))
		return path + 1;
	return path;
}

FILE *fopen(const char *path, const char *mode)
{
	FILE *(*real)(const char *, const char *) = dlsym(RTLD_NEXT, "fopen");
	if (!real)
		die("missing real fopen");
	return real(fixture_path(path), mode);
}

DIR *opendir(const char *path)
{
	DIR *(*real)(const char *) = dlsym(RTLD_NEXT, "opendir");
	if (!real)
		die("missing real opendir");
	return real(fixture_path(path));
}

int stat(const char *path, struct stat *st)
{
	int (*real)(const char *, struct stat *) = dlsym(RTLD_NEXT, "stat");
	if (!real)
		die("missing real stat");
	return real(fixture_path(path), st);
}

int open(const char *path, int flags, ...)
{
	int (*real)(const char *, int, ...) = dlsym(RTLD_NEXT, "open");
	mode_t mode = 0;

	if (!real)
		die("missing real open");
	if ((!strncmp(path, "/dev/", 5) || !strncmp(path, "ubi", 3)) &&
	    (flags & O_ACCMODE) != O_RDONLY) {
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
	return real(fixture_path(path), flags, mode);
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
	if (source && fs && (!strcmp(source, "ubi1:openwrt_data") ||
			   !strcmp(source, "ubi1:rootfs_data")) &&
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
	if (source && fs && !strcmp(source, "overlayfs:/tmp/overlay") &&
	    !strcmp(target, "/mnt") && !strcmp(fs, "overlay")) {
		record("backup-ready");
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
