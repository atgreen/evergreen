# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Run upstream test files unchanged, outside their source library trees."""
from hashlib import sha256
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
from urllib.request import urlopen

root = Path(__file__).resolve().parents[2]
binary = root / "target/release/egscm"
chibi = Path(os.environ.get("CHIBI_SCHEME", root / "build/chibi-scheme")).resolve()
akku = [os.environ.get("AKKU", "akku")]
if "AKKU_SOURCE" in os.environ:
    source = Path(os.environ["AKKU_SOURCE"]).resolve()
    akku = ["chezscheme", "--libdirs", str(source / ".akku/lib"),
            "--program", str(source / "bin/akku.sps")]
meta = "2d6a9fc514050f75802ef0003cfbf4846602a3ee"


def download(url, digest):
    with urlopen(url, timeout=60) as response:
        data = response.read()
    if sha256(data).hexdigest() != digest:
        raise SystemExit(f"Wrong SHA-256 for {url}")
    return data


def suite(name, source, expected, *options):
    p = subprocess.run([binary, *options, "-"], cwd=work, input=source,
                       env={"HOME": str(work), "PATH": ""}, timeout=120,
                       capture_output=True)
    output = p.stdout.decode()
    lines = [" ".join(line.split()) for line in output.splitlines()]
    summary = [line for line in lines if line.startswith("# of ")]
    if (p.returncode or p.stderr or summary != expected
            or any(line.startswith(("FAIL", "XPASS", "not ok")) for line in lines)):
        raise SystemExit(f"{name} failed ({p.returncode})\n{output}\n{p.stderr.decode()}")
    print(name, *summary, sep="\n", flush=True)


with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    upstream = download(f"https://raw.githubusercontent.com/scheme-requests-for-implementation/"
                        f"srfi-64/{meta}/srfi-64-test.scm",
                        "cdfcc622c78736846b8a0e2cd8bf80183f5ac8ec82b79ef3af0567b877223ff8")
    suite("SRFI 64 meta-tests", b"(import (scheme base) (scheme cxr) (scheme write) "
          b"(scheme read) (scheme eval) (scheme repl) (scheme inexact) "
          b"(scheme complex) (srfi 64))\n" + upstream,
          ["# of expected passes 51", "# of expected failures 2"])

    snow = work / "lassik-string-inflection-0.2.tgz"
    snow.write_bytes(download("https://snow-fort.org/s/lassi.io/lassi/lassik/string-inflection/"
                              "0.2/distfiles/" + snow.name,
                              "c9ad9fe11d0c5243609382d365b4ae3d81b9177ddebcb47abe76aaf1a83352ff"))
    (work / ".snow").mkdir()
    subprocess.run([chibi / "tools/snow-chibi", "--noimage", "-y", "--impls=chibi",
                    "--update-strategy=never", f"--install-prefix={work}", "install", snow],
                   cwd=work, env=dict(os.environ, HOME=tmp, CHIBI=str(chibi / "chibi-scheme"),
                                      CHIBI_MODULE_PATH=str(chibi / "lib"),
                                      PATH=f"{chibi}:{os.environ['PATH']}", LD_LIBRARY_PATH=str(chibi)),
                   check=True, timeout=120)
    with tarfile.open(snow) as archive:
        suite("Snow Fort", archive.extractfile(
            "lassik-string-inflection-0.2/lassik/string-inflection-test.scm").read(),
            ["# of expected passes 18"], "--snow", work)

    project = work / "project"
    shutil.copytree(root / "tests/languages/akku", project)
    subprocess.run([*akku, "install"], cwd=project, timeout=180, check=True)
    for package, expected in [
        ("tap", ["# of expected passes 15", "# of skipped test 4", "# of total tests 19"]),
        ("number-util", ["# of expected passes 4", "# of total tests 4"]),
    ]:
        test, = (project / ".akku/src").glob(f"*/*/retropikzel/{package}/test.scm")
        suite("Akku " + package, test.read_bytes(), expected, "--akku", project)
