# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Run pinned suites against libraries installed in temporary prefixes."""
from hashlib import sha256
import json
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
packages = json.loads(Path(__file__).with_name("packages.json").read_text())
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


def install_snow(archive):
    result = subprocess.run([chibi / "tools/snow-chibi", "--noimage", "-y", "--impls=chibi",
                    "--update-strategy=never", f"--install-prefix={work}", "install", archive],
                   cwd=work, env=dict(os.environ, HOME=str(work), CHIBI=str(chibi / "chibi-scheme"),
                                      CHIBI_MODULE_PATH=str(chibi / "lib"),
                                      PATH=f"{chibi}:{os.environ['PATH']}", LD_LIBRARY_PATH=str(chibi)),
                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=120)
    # Snow's -y can accept a failed pre-install test and return success.
    log = result.stdout
    if (result.returncode or log.splitlines().count("All tests passed.") != 1
            or "ERROR" in log or "FAIL" in log):
        raise SystemExit(f"Snow test or install failed for {archive.name}\n{log}")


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
    install_snow(snow)
    with tarfile.open(snow) as archive:
        suite("Snow Fort", archive.extractfile(
            "lassik-string-inflection-0.2/lassik/string-inflection-test.scm").read(),
            ["# of expected passes 18"], "--snow", work)

    for name, expected in [
        ("nytpu-getopt", ["# of expected passes 55"]),
        ("nytpu-contracts", ["# of expected passes 25"]),
        ("rapid-test", ["# of expected passes 51", "# of expected failures 2"]),
        ("rapid-box", ["# of expected passes 3"]),
    ]:
        entry = packages[name]
        package = work / Path(entry["url"]).name
        package.write_bytes(download(entry["url"], entry["sha256"]))
        with tarfile.open(package) as archive:
            if name == "nytpu-contracts":
                # Chibi runs this suite from the installer's working directory.
                fixture = work / "contracts.scm"
                fixture.write_bytes(archive.extractfile(f"{package.stem}/contracts.scm").read())
            install_snow(package)
            test = archive.extractfile(f"{package.stem}/{entry['test']}").read()
            if name.startswith("rapid-"):
                # Snow installs the public library. Load the separate test
                # library from the archive, never a second production copy.
                file = "rapid/" + name.removeprefix("rapid-") + "-test.sld"
                (work / "rapid").mkdir(exist_ok=True)
                (work / file).write_bytes(archive.extractfile(f"{package.stem}/{file}").read())
            if name == "nytpu-contracts":
                installed = work / "share/snow/chibi/nytpu/contracts.scm"
                if installed.read_bytes() != fixture.read_bytes():
                    raise SystemExit("Snow changed the contracts library body")
                fixture.unlink()
                fixture.symlink_to(installed)
        suite("Snow " + name, test, expected, "--snow", work, "-I", work)

    project = work / "project"
    shutil.copytree(root / "tests/languages/akku", project)
    subprocess.run([*akku, "install"], cwd=project, timeout=180, check=True)
    for package, expected in [
        ("tap", ["# of expected passes 15", "# of skipped test 4", "# of total tests 19"]),
        ("number-util", ["# of expected passes 4", "# of total tests 4"]),
        *((name, [f"# of expected passes {n}", f"# of total tests {n}"]) for name, n in [
            ("vector3", 1), ("vector2", 1), ("assert", 2), ("alist-util", 8),
            ("memoize", 5), ("write-util", 2), ("vector-keys", 3),
        ]),
    ]:
        test, = (project / ".akku/src").glob(f"*/*/retropikzel/{package}/test.scm")
        source = test.read_bytes()
        if package == "write-util":
            # Confine its shared scratch file to the private working directory.
            if source.count(b"/tmp/mouthtestfile") != 4:
                raise SystemExit("unexpected write-util fixture paths")
            source = source.replace(b"/tmp/mouthtestfile", b"mouthtestfile")
        suite("Akku " + package, source, expected, "--akku", project)
