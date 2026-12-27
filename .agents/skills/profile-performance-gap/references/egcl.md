# EGCL and SBCL on Linux x86-64

Work from the designated performance worktree. Read its GOAL.md and RESUME.md when present. Track the hypothesis, path, predicted saving, controls and outcome in Beads. Preserve the existing measurements and unrelated edits.

## Set up fresh storage

Use a disk-backed worktree directory for all temporary files. Check the filesystem and space before building, sampling or duplicating artifacts.

```bash
export TMPDIR="$PWD/build/characters"
export TMP="$TMPDIR" TEMP="$TMPDIR"
mkdir -p "$TMPDIR"
df -hT "$TMPDIR"
trial=$(mktemp -d "$TMPDIR/profile.XXXXXXXX")
git status -sb
git rev-parse HEAD
```

Use the normal bundled build and default automatic T2 for acceptance. Save distinct binaries and hashes. Confirm that a source edit rebuilt the expected artifact. For diagnosis only, compare the same program with EGCL_AUTO_T2=0. Unset the variable to restore the default. Keep T1 and T2 as the only tiers.

## Measure and profile

- Use bench/apps/run.py for the application harness. Its default logs are replaced on each run and installing different pins can replace dependencies. When preserving prior data, give the harness a private WORK directory or run an isolated copy within the trial directory. An alternate output TSV alone leaves log paths unchanged.
- For CL-JSON use the unmodified RUN and checksum. Measure phases separately with bench/apps/diagnose-json.py. Compare builds with `python3 bench/apps/paired.py "$before" "$after" "$trial/paired"` using absolute executable paths, a fresh output directory and the same pinned dependencies. The default is 21 groups. Reserve that expense for milestones. Keep other heavy jobs off the timing CPUs.
- Follow docs/user/runtime-tools.md for native code maps. Give each diagnostic EGCL process fresh absolute EGCL_PERF_MAP and EGCL_PERF_JITDUMP paths beneath the trial directory. The numeric shorthand for the map writes to memory-backed temporary storage on this machine. Leave the variables unset for acceptance runs.
- Match optimized SBCL's policy and the exact request number. In the harness, attach after BENCH-READY, send GO after attachment, and stop at BENCH-DONE. Capture Linux user CPU stacks with `perf record -o "$trial/perf.data" -e cpu-clock:u -F 997 -g --user-callchains -t "$tid"` for a selected main thread. Use fresh paths for each process. Check attachment, lost events and sample coverage. For CPU-clock samples use that thread's user CPU delta for the same interval. Separate compiler and GC activity and preserve pauses in the elapsed results.
- Resolve JIT addresses against that run's map, retaining T1 and T2 labels. Capture SBCL code names in the measured process before exit. Compare executed bytes from the EGCL dump with SBCL DISASSEMBLE. Separate cold fallback code from hot instructions. Use a frame-pointer diagnostic build if needed and repeat timing with normal binaries.

## Choose the next experiment

From the repository root, try the recorded example.

```bash
python3 .agents/skills/profile-performance-gap/scripts/rank_paths.py bench/apps/flame-6976bc70.csv
```

In that snapshot decode had 1.403 extra seconds. Its largest child was key handling at 0.445, including conversion at 0.313. Encoding had 1.069 extra seconds, including association lists at 0.770. Compare the latter with the individual decode branches before committing to a deep change. GC is separate in this CSV. The corresponding SVG includes GC in full stacks.

Useful falsification examples from earlier runs include the following.

- A larger symbol cache addressed millions of conflicts but reduced CL-JSON cycles by only 0.35% in two pairs. The additional storage had little demonstrated value.
- Babel's encoder called numeric helpers where SBCL used a shift and byte extraction. Removing those calls cut user cycles by about 17% in six pairs. Elapsed variation still prevented a confident wall-time claim.
- Closing the gap on CL-JSON requires independent checks. Choose an application that exercises the change, such as YASON for JSON output, CL-PPCRE for text processing or Babel for transcoding. Confirm the shared operation appears there.

Keep benchmark data, coverage checks, regression tests and charts together. Use the repository's relevant gates for the affected layers. Check tests/library/run.sh for Lisp behavior, tests/asdf/default-promotion.py for installed code, and tests/selfhost/cold.sh for the native image. A quick experiment does not replace the release gates in GOAL.md.
