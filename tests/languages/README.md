# Evergreen language checks

On Linux x86-64 run `python3 tests/languages/truth.py` for the direct Core
check. It builds the existing Rust example offline and compares eighteen
native results. The fixture uses fresh objects for distinct identities.
Run `make test-egs` for the Scheme reader and isolated application tests.

## EGCL reference measurements

The first build used `make` at `21d88cd4022b4e54e7729e40fbd7218b80d849c2`
on Linux 7.3.9 x86-64, Intel Core Ultra 7 255H, SBCL 2.6.11, Rust and Cargo
1.94.1 and GCC 16.2.1. This is the default build with sparse profiling.
Use the same build settings on both revisions.

```sh
make
tests/languages/measure-egcl.sh 6 target/release/egcl
make test-ansi
python3 tests/ansi.py --loop-final-index last --trap-underflow iteration numbers
```

The executable was 54,434,224 bytes. The existing launch test starts a
fresh process for each sample, checks that adding 3 and 4 produces 7 and
includes exit time. Median EGCL launch was 347.69 ms over 16 runs with
a warm filesystem cache. The application rows below each have three
warmups and five measured runs pinned to CPU 6. Allocation includes
snapshot overhead. The workloads check their own answers.

| Workload | Median ms | Range ms | Bytes per run |
| --- | ---: | ---: | ---: |
| Takeuchi, sum 1,400 | 53.856 | 53.576–54.201 | 1,264 |
| Sort a million elements, checked order and extrema | 177.639 | 175.276–188.265 | 16,003,360 |

The host was also running tests. Use these numbers as a reference for
reproduction. Compare paired runs on a quiet machine for performance claims.

The pinned ANSI suite at `941290a6151b1c0e5ede819739fe5f46d4b3d6b6`
completed all 24 chapters with 21,942 passes and 12 failures. The default
command returns nonzero. All four iteration and eight numbers differences
match [the documented choices](../../docs/user/ansi.md). The second command
for those chapters passed all 2,287 cases.
