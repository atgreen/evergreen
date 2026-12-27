# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Time the UIOP quoting workload in tests/asdf/auto.py on a profiled bundle."""
import argparse
import csv
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("binary", type=Path)
parser.add_argument("--repeat", type=int, default=1)
parser.add_argument("--timeout", type=float, default=35)
args = parser.parse_args()
writer = csv.writer(sys.stdout)
writer.writerow(["repetition", "mode", "characters", "seconds", "result"])
failed = False
for rep in range(args.repeat):
    for mode in ("0", "background"):
        with (tempfile.TemporaryDirectory() as home, tempfile.TemporaryFile(mode="w+") as err,
              subprocess.Popen([args.binary.resolve()], text=True, cwd=home,
                               env=dict(HOME=home, PATH="/nonexistent", EGCL_AUTO_T2=mode),
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=err) as proc):
            try:
                # The zero-length warmup includes startup. Keep the same
                # process and let the background worker accumulate heat.
                for n in (0, 32, 256, 2048, 8192, 16383, 17000):
                    start = time.monotonic()
                    print(rf'(length (with-output-to-string (s) '
                          rf'(uiop/launch-program::escape-sh-token-within-double-quotes '
                          rf'(make-string {n} :initial-element #\a) s)))',
                          file=proc.stdin, flush=True)
                    if not select.select([proc.stdout], [], [], args.timeout)[0]:
                        writer.writerow([rep, mode, n, "", "timeout"])
                        failed = True
                        break
                    value = proc.stdout.readline().strip()
                    elapsed = time.monotonic() - start
                    writer.writerow([rep, mode, n, round(elapsed, 5), value])
                    if value != str(n + 2):
                        raise RuntimeError((mode, n, value))
                else:
                    proc.communicate(":quit\n", timeout=15)
                    if proc.returncode:
                        raise RuntimeError(proc.returncode)
            finally:
                if proc.poll() is None:
                    proc.kill()
                proc.wait()
                err.seek(0)
                for line in err:
                    if not line.startswith("T1\t"):
                        print(line, end="", file=sys.stderr)
sys.exit(int(failed))
