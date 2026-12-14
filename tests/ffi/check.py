# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Compare the pinned sibling CFFI backend's dependencies with the FFI contract."""
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parents[2]
fork = root.parent / 'cffi'
pin = 'ee7e4ea5238efce6ce4be7d6f0f29699884ad791'
files = ['src/cffi-egcl.lisp', 'src/cffi-egcl-fsbv.lisp']
pattern = re.compile(r'egcl-ffi:([a-z0-9%-]+)', re.I)
required = set()
for filename in files:
    source = subprocess.check_output(['git', '-C', fork, 'show', f'{pin}:{filename}'], text=True)
    for line in source.splitlines():
        required.update(pattern.findall(line.split(';', 1)[0].upper()))
contract = (root / 'docs/ffi.md').read_text().split('## Runtime requirements')[0]
boot = (root.parent / 'evergreen/lib/boot.lisp').read_text().upper()
if not required:
    raise SystemExit('No EGCL-FFI references found')
for label, names in [('Evergreen', set(pattern.findall(boot))),
                     ('contract', set(re.findall(r'[A-Z][A-Z0-9%-]*', contract)))]:
    if required - names:
        raise SystemExit(f'{label} missing {sorted(required - names)}')
print(f'{len(required)} CFFI reference names found in both Evergreen and the eg2 contract')
