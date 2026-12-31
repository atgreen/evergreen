# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Run the language checks with pinned, mandatory reference implementations."""
from hashlib import sha256
import os
from pathlib import Path
import subprocess
import sys
from urllib.request import urlopen

from r7rs import PIN

root = Path(__file__).resolve().parents[2]
jars = [
    ("clojure", "1.12.5", "dfdee131460216a84fef22e537bb0d0579965f8f70338d748323dff26f8e5a8b"),
    ("spec.alpha", "0.5.238", "94cd99b6ea639641f37af4860a643b6ed399ee5a8be5d717cff0b663c8d75077"),
    ("core.specs.alpha", "0.4.74", "eb73ac08cf49ba840c88ba67beef11336ca554333d9408808d78946e0feb9ddb"),
]


def reference_jar(name, version, checksum):
    relative = f"org/clojure/{name}/{version}/{name}-{version}.jar"
    path = Path.home() / ".m2/repository" / relative
    if not path.is_file():
        path = root / "build/lisp-references" / relative
    if path.is_file():
        data = path.read_bytes()
    else:
        with urlopen(f"https://repo.maven.apache.org/maven2/{relative}", timeout=60) as response:
            data = response.read()
    if sha256(data).hexdigest() != checksum:
        raise SystemExit(f"Wrong SHA-256 for {relative}")
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
    return str(path)


def run(*args):
    print("+", *args, flush=True)
    subprocess.run(args, cwd=root, check=True)


def main():
    if not __debug__ or os.environ.get("PYTHONOPTIMIZE"):
        raise SystemExit("Language checks require Python assertions")
    os.environ["CLOJURE_REFERENCE"] = os.pathsep.join(reference_jar(*jar) for jar in jars)
    run("java", "-cp", os.environ["CLOJURE_REFERENCE"], "clojure.main", "-e",
        '(assert (= "1.12.5" (clojure-version)))')
    suite = Path(os.environ.get("CHIBI_SCHEME", root / "build/chibi-scheme")).resolve()
    if not suite.exists():
        run("git", "clone", "--no-checkout", "https://github.com/ashinn/chibi-scheme.git", suite)
        run("git", "-C", suite, "checkout", "--detach", PIN)
    head = subprocess.check_output(["git", "-C", suite, "rev-parse", "HEAD"], text=True).strip()
    if head != PIN:
        raise SystemExit(f"Expected Chibi {PIN} in {suite}, found {head}")
    run("git", "-C", suite, "diff", "--exit-code", "HEAD", "--")
    run("make", "-C", suite)
    run("make", "-C", suite, "test-r7rs")
    run(sys.executable, "tests/languages/truth.py")
    run(sys.executable, "tests/languages/image.py")
    run("make", "test-lisps-standalone", "test-language-recovery", "test-language-words")
    run(sys.executable, "tests/languages/r7rs.py", "--reference", "--suite", suite)
    run(sys.executable, "tests/languages/chibi-srfi.py", "--suite", suite)
    run("make", "test-egscm", "test-egclj")


if __name__ == "__main__":
    main()
