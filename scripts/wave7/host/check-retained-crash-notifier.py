#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Exercise the actual retained crash reporter against host kernel-API stubs."""

import argparse
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile


def find_section(source, pattern):
    match = re.search(pattern, source, flags=re.MULTILINE | re.DOTALL)
    if not match:
        raise ValueError(f"provider section missing from kernel source: {pattern}")
    return match[0] + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kernel", type=Path, help="prepared Linux source with patch 0530 applied")
    args = parser.parse_args()
    here = Path(__file__).resolve().parent
    repo = here.parents[2]
    fixture = here / "retained-crash-notifier-fixture.c"
    patch = repo / "target/linux/qualcommbe/patches-6.18/0531-remoteproc-notify-retained-mpd-crashes.patch"
    core = Path("drivers/remoteproc/remoteproc_core.c")
    header = Path("include/linux/remoteproc.h")

    with tempfile.TemporaryDirectory(prefix="retained-crash-notifier-") as directory:
        work = Path(directory)
        for file in (core, header):
            (work / file).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(args.kernel / file, work / file)
        with patch.open() as changes:
            subprocess.run(["patch", "-p1", "--fuzz=0"], cwd=work, stdin=changes, check=True)

        header_source = (work / header).read_text()
        (work / "reporter.h").write_text(
            find_section(header_source, r"^enum rproc_crash_type \{.*?^\};$")
            + find_section(header_source, r"^#ifdef CONFIG_QCOM_Q6V5_MPD_RETAINED\n.*?^#endif$")
        )
        (work / "reporter.c").write_text(
            find_section(
                (work / core).read_text(),
                r"^static const char \* const rproc_crash_names\[\] = \{"
                r".*?^static const char \*rproc_crash_to_string\(.*?^\}",
            )
            + find_section(
                (work / core).read_text(),
                r"^#ifdef CONFIG_QCOM_Q6V5_MPD_RETAINED\n"
                r"static ATOMIC_NOTIFIER_HEAD\(rproc_retained_crash_chain\);"
                r".*?^EXPORT_SYMBOL\(rproc_report_crash\);$",
            )
        )
        compiler = shlex.split(os.environ.get("CC", "cc"))
        for retained in (False, True):
            flags = ["-DCONFIG_QCOM_Q6V5_MPD_RETAINED"] if retained else []
            program = work / "test-reporter"
            subprocess.run(
                compiler + ["-std=c11", "-Wall", "-Wextra", "-Werror", "-I", str(work)]
                + flags + [str(fixture), "-o", str(program)],
                check=True,
            )
            subprocess.run([program], check=True)

    print("Wave7 retained crash notifier provider verified")


if __name__ == "__main__":
    main()
