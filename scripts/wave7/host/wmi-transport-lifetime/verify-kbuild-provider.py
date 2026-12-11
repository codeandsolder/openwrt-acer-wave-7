#!/usr/bin/env python3
"""Verify a linked ARM64 Kbuild kernel and an exact modular provider ABI."""
import argparse
import json
from pathlib import Path
import runpy

audit = runpy.run_path(str(Path(__file__).with_name('audit-kernel-module-closure.py')))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('kernel', type=Path, help='completed normal Kbuild directory')
    parser.add_argument('owner', help='exact Module.symvers owner (relative path without .ko)')
    parser.add_argument('--require-gpl', action='append', default=[],
                        help='require an unnamespaced GPL-only provider export')
    args = parser.parse_args()
    kernel = args.kernel.resolve(strict=True)
    symvers = kernel / 'Module.symvers'
    _, linked = audit['verify_linked_images'](
        symvers, [(kernel / 'vmlinux', kernel / 'arch/arm64/boot/Image')]
    )[0]
    result = audit['verify_module_provider'](symvers, kernel, args.owner, args.require_gpl)
    result['linked_kernel'] = linked
    result['kernel_symvers_sha256'] = audit['digest'](symvers)
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == '__main__':
    main()
