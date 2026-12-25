#!/usr/bin/env python3
# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Build the API 4 Android runtime directory from the EGCL runtime.

Each host's libegcl_android.so is the runtime library with the android-app
feature and that host's bundled egcl executable compiled in. The output
directory is what egcl-apk-asdf and egcl-android-new read, and what the
egcl-target-android package installs as /usr/libexec/egcl/android/.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tomllib

ROOT = Path(__file__).resolve().parents[2]
HOSTS = {'aarch64-linux-android': ('arm64-v8a', 183), 'x86_64-linux-android': ('x86_64', 62)}


def check_elf(path, machine):
    """Check ELF64 machine and 16 KiB load/RELRO layout without a host binutils dependency."""
    data = path.read_bytes()
    if data[:6] != b'\x7fELF\x02\x01' or int.from_bytes(data[18:20], 'little') != machine:
        raise ValueError(f'Wrong Android ELF architecture: {path}')
    phoff = struct.unpack_from('<Q', data, 32)[0]
    size, count = struct.unpack_from('<HH', data, 54)
    loads = 0
    for i in range(count):
        kind, flags, offset, address, physical, filesz, memsz, align = struct.unpack_from('<IIQQQQQQ', data, phoff + i * size)
        if kind == 1:
            loads += 1
            if align < 16384 or (address - offset) % 16384:
                raise ValueError(f'ELF LOAD is not 16 KiB aligned: {path}')
        if kind == 0x6474e552 and (address + memsz) % 16384:
            raise ValueError(f'ELF RELRO end is not 16 KiB aligned: {path}')
    if not loads:
        raise ValueError(f'No ELF LOAD segments: {path}')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--ndk', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True, help='runtime directory to create')
    parser.add_argument('--image', action='append', required=True, metavar='HOST=EXECUTABLE',
                        help='bundled egcl executable for a host, for example x86_64-linux-android=target/release/egcl')
    parser.add_argument('--target-dir', type=Path, default=ROOT / 'target/android-runtime')
    parser.add_argument('--offline', action='store_true')
    args = parser.parse_args()
    images = dict(spec.split('=', 1) for spec in args.image)
    unknown = set(images) - set(HOSTS)
    if unknown:
        parser.error(f'unknown hosts: {", ".join(sorted(unknown))}')
    ndk = args.ndk.resolve()
    output = args.output.resolve()
    tools = ndk / 'toolchains/llvm/prebuilt/linux-x86_64/bin'
    output.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env.pop('CARGO_ENCODED_RUSTFLAGS', None)
    metadata = {# Must match egcl_android_api_version in runtime/src/android.
                'api': 4, 'version': tomllib.loads((ROOT / 'Cargo.toml').read_text())['workspace']['package']['version'],
                'min_sdk': 28, 'ndk': (ndk / 'source.properties').read_text(), 'hosts': {}}
    for host, image in sorted(images.items()):
        abi, machine = HOSTS[host]
        compiler = tools / f'{host}28-clang'
        if not compiler.is_file():
            raise ValueError(f'Missing NDK compiler: {compiler}')
        env[f'CARGO_TARGET_{host.upper().replace("-", "_")}_LINKER'] = str(compiler)
        env[f'CC_{host.replace("-", "_")}'] = str(compiler)
        env[f'AR_{host.replace("-", "_")}'] = str(tools / 'llvm-ar')
        env['EGCL_ANDROID_IMAGE'] = str(Path(image).resolve())
        command = ['cargo', 'rustc', '--locked', '--release', '--manifest-path', str(ROOT / 'Cargo.toml'),
                   '--target-dir', str(args.target_dir.resolve()), '-p', 'egcl-runtime', '--lib',
                   '--features', 'android-app', '--target', host, '--crate-type', 'cdylib']
        if args.offline:
            command.append('--offline')
        subprocess.run(command, cwd=ROOT, env=env, check=True)
        destination = output / host / 'libegcl_android.so'
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(args.target_dir.resolve() / host / 'release/libegcl_runtime.so', destination)
        subprocess.run([tools / 'llvm-strip', '--strip-unneeded', destination], check=True)
        check_elf(destination, machine)
        metadata['hosts'][host] = {'abi': abi, 'sha256': hashlib.sha256(destination.read_bytes()).hexdigest()}
    (output / 'runtime.json').write_text(json.dumps(metadata, indent=2) + '\n')
    shutil.copytree(ROOT / 'packaging/android/templates', output / 'templates', dirs_exist_ok=True)
    shutil.copy2(ROOT / 'packaging/android/build-apk.py', output / 'build-apk.py')
    print(f'Android runtime for {", ".join(sorted(images))} in {output}')


if __name__ == '__main__':
    main()
