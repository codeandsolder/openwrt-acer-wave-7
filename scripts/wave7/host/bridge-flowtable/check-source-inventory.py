#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Record and verify the paths of a clean, patched kernel source tree."""

import argparse
import json
import os
from pathlib import Path
import tempfile


def inventory(root):
    root = Path(root).resolve(strict=True)
    if not (root / "Makefile").is_file():
        raise ValueError(f"not a kernel source tree: {root}")
    if (root / ".config").exists() or (root / "include/config/auto.conf").exists():
        raise ValueError("inventory requires a clean source tree")
    entries = {}
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in sorted(dirs + files):
            path = Path(directory) / name
            relative = path.relative_to(root).as_posix()
            if relative == ".git":
                if name in dirs:
                    dirs.remove(name)
                continue
            if path.is_symlink():
                entries[relative] = ["symlink", os.readlink(path)]
            elif path.is_file():
                entries[relative] = ["file"]
            elif not path.is_dir():
                raise ValueError(f"unsupported source entry: {relative}")
    return entries


def verify(expected, actual):
    missing = expected.keys() - actual.keys()
    unexpected = actual.keys() - expected.keys()
    changed = {p for p in expected.keys() & actual.keys() if expected[p] != actual[p]}
    if missing or unexpected or changed:
        details = []
        for label, paths in (("missing", missing), ("unexpected", unexpected),
                             ("changed type/target", changed)):
            if paths:
                details.append(f"{label} ({len(paths)}): " + ", ".join(sorted(paths)[:20]))
        raise ValueError("; ".join(details))


def selftest():
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        (root / "Makefile").touch()
        (root / "arch").mkdir()
        (root / "arch/vmlinux.lds.S").touch()
        (root / "arch/link").symlink_to("vmlinux.lds.S")
        (root / ".git").mkdir()
        (root / ".git/index").touch()
        expected = inventory(root)
        assert ".git/index" not in expected
        verify(expected, inventory(root))
        for path, replacement in (("arch/vmlinux.lds.S", None), ("arch/link", "elsewhere")):
            target = root / path
            target.unlink()
            if replacement:
                target.symlink_to(replacement)
            try:
                verify(expected, inventory(root))
            except ValueError as exc:
                assert path in str(exc)
            else:
                raise AssertionError(f"accepted inventory mismatch: {path}")
            if replacement:
                target.unlink()
                target.symlink_to("vmlinux.lds.S")
            else:
                target.touch()
        (root / "unexpected").touch()
        try:
            verify(expected, inventory(root))
        except ValueError as exc:
            assert "unexpected" in str(exc)
        else:
            raise AssertionError("accepted unexpected file")
    print("SOURCE_INVENTORY_SELFTEST_PASS")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("record", "verify", "selftest"))
    parser.add_argument("source", nargs="?")
    parser.add_argument("manifest", nargs="?")
    args = parser.parse_args()
    if args.mode == "selftest":
        selftest()
        return
    if not args.source or not args.manifest:
        parser.error("record/verify require SOURCE MANIFEST")
    manifest = Path(args.manifest).resolve()
    root = Path(args.source).resolve(strict=True)
    if manifest.is_relative_to(root):
        parser.error("manifest must be outside source tree")
    try:
        actual = inventory(root)
        if args.mode == "record":
            with manifest.open("x") as output:
                json.dump(actual, output, sort_keys=True, separators=(",", ":"))
                output.write("\n")
        else:
            verify(json.loads(manifest.read_text()), actual)
    except (OSError, ValueError) as exc:
        parser.exit(1, f"source inventory: {exc}\n")
    print(f"SOURCE_INVENTORY_{args.mode.upper()}_PASS entries={len(actual)}")


if __name__ == "__main__":
    main()
