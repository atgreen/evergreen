# Where automatic T2 runs

Use a Linux x86-64 host with precise retired instruction sampling, perf,
GNU objdump and the pinned Babel ports from tests/asdf/README.md.
Select cores and an event for the same PMU. On this hybrid host cores
3 and 4 belong to cpu_core. On a single PMU try the default instructions:upp.

```sh
python3 bench/fasl/test_traffic.py
compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp
for period in 200003 199999 201007; do
  taskset -c 3,4 python3 bench/fasl/traffic.py target/release/egcl \
    --adaptive --event cpu_core/instructions/upp --period "$period" >"build/traffic-$period.csv"
done
```

Each phase starts a fresh process with an empty PATH. Cold builds Babel,
warm reuses the same 51 FASLs and checks sizes and timestamps. Both
verify a UTF-8 round trip outside the sample window. Compiler runs four
COMPILE-FILE calls on compiler/assign.lisp using the resident compiler.
Only the requesting thread is measured, from ASDF readiness through the
reply. This excludes background compilation, startup and shutdown.

Each CSV row counts sampled instruction addresses for a tier-qualified
symbol, combining bodies with the same name. Unmapped includes runtime
and any code outside jitdump. Overlapping or reused ranges with different
code or names invalidate the run. Ordering of perf events is immaterial.
Undecoded counts mapped samples off decoded instruction boundaries.
Stack columns count explicit MOV-family transfers through RBP or RSP
with a simple displacement. They include argument and GC traffic and
exclude implicit accesses like PUSH and RET. Register moves include
extensions. These are instruction shares. They cannot establish elapsed
time, exact spill counts or how much faster promotion would be.

## Adaptive baseline at e38621df1

Medians of the three runs above. Named means T1 plus T2. All mapped
samples decoded. T2 shares include executed T2 bodies regardless of
when they were installed.

| Request | All samples | Named samples | T2 / all | T2 / named | Stack moves / named |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cold Babel | 254174 | 164803 | 5.35% | 8.24% | 30.65% |
| Cached Babel | 21877 | 13969 | 1.67% | 2.61% | 30.01% |
| Resident compiler | 81182 | 54493 | 5.41% | 8.07% | 31.07% |

T1 EGCL-HASH::%FIND-ENTRY accounted for about 42% stack moves within
its own samples in both cold Babel and the resident compiler. Inspect
its promotion decisions and generated calls before tuning the allocator.
