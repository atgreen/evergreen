"""Count linked T1 bodies in fresh processes sharing only the ASDF cache."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

here = Path(__file__).resolve().parent
binary = here.parents[1] / "target/release/egcl-asdf-profile"
threshold = {"entry": 1024, "backedge": 16384}


def report(phase, sites):
    hot = {key[0] for key, hits in sites.items() if hits >= threshold[key[2]]}
    print(phase, len(hot), "linked definitions over threshold")
    for name in ("ASDF/COMPONENT::FIND-COMPONENT", "ASDF/SESSION::SESSION-CACHE",
                 "EGCL.XC::SESSION-WORLD"):
        print(name, sum(v for k, v in sites.items() if k[2:] == ("entry", name)))
    for prefix in ("ASDF/", "UIOP/", "EGCL.XC::"):
        rows = [(hits, key) for key, hits in sites.items() if key[-1].startswith(prefix)]
        print(prefix, len({key[0] for _, key in rows if key[0] in hot}), "hot")
        for hits, (_, op, kind, name) in sorted(rows, reverse=True)[:3]:
            print(f"  {hits:9} {kind} {name} op={op}")


with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    env = dict(PATH="/nonexistent", HOME=directory,
               CL_SOURCE_REGISTRY="(:source-registry :ignore-inherited-configuration)")
    for name in ["egcl-asdf-probe.asd", "package.lisp", "consumer.lisp"]:
        shutil.copyfile(here / name, work / name)

    def run(forms):
        p = subprocess.run([binary], cwd=work, env=env, text=True, input=forms,
                           capture_output=True, timeout=90, check=True)
        sites = {}
        for line in p.stderr.splitlines():
            tier, slot, rev, op, kind, hits, name = line.split("\t")
            assert tier == "T1" and rev == "1" and kind in threshold, line
            key = (int(slot), int(op), kind, json.loads(name))
            assert key not in sites and int(hits) > 0, line
            sites[key] = int(hits)
        return p.stdout.splitlines(), sites

    for n in [0, 3, 1]:
        output, counts = run("(asdf:asdf-version)\n" * n)
        assert output == ['"3.3.7"'] * n
        assert sum(v for k, v in counts.items()
                   if k[2:] == ("entry", "ASDF/UPGRADE::ASDF-VERSION")) == n

    for phase, repeats in [("cold", 1), ("warm", 1), ("warm x5", 5)]:
        output, counts = run(
            '(asdf:load-asd (truename "egcl-asdf-probe.asd"))\n'
            + '(asdf:load-system "egcl-asdf-probe")\n' * repeats
            + '(uiop:symbol-call :egcl-asdf-probe :answer)\n')
        assert output[-1:] == ["42"], output
        assert (work / "compiled.log").read_text() == "package\nconsumer\n", phase
        assert any(k[2] == "backedge" and k[-1].startswith("ASDF/") for k in counts)
        if repeats > 1:
            assert any(k[2] == "entry" and k[-1].startswith("ASDF/")
                       and hits >= threshold["entry"] for k, hits in counts.items())
        report(phase, counts)
