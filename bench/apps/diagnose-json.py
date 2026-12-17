# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Run separate CL-JSON allocation probes with the comparison suite's sources."""

import os
import subprocess

import run


def main():
    deps = run.install_deps()
    probe = run.WORKLOADS / "json" / "diagnostics.lisp"
    commands = {
        "egcl": [run.ROOT / "target/release/egcl"],
        "sbcl": ["sbcl", "--noinform", "--no-sysinit", "--no-userinit", "--disable-debugger"],
    }
    for name, command in commands.items():
        forms = run.prelude(name, "json", deps)
        forms += f'(load "{probe}")\n(bench-app::diagnose-json)\n'.encode()
        log = run.WORK / f"{name}-json-diagnostics.log"
        print(name, log, flush=True)
        env = dict(os.environ, XDG_CACHE_HOME=str(run.WORK / "cache" / name))
        with log.open("wb") as output:
            subprocess.run(command, cwd=run.WORK, input=forms, env=env, stdout=output,
                           stderr=subprocess.STDOUT, timeout=300, check=True)
        if b"JSON-DIAGNOSTICS-PASSED" not in log.read_bytes().splitlines():
            raise SystemExit(f"{name} could not validate the workload. See {log}")


if __name__ == "__main__":
    main()
