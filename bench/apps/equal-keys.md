# Where the EQUAL hash benchmark spends its time

EGCL took **88.07 ms** on the [fresh-key workload](workloads/hash/run.lisp),
down from **167.27 ms** at [74040810](https://github.com/atgreen/evergreen/commit/7404081006bc5959c969195ee8a83dcff0b00c6c).
SBCL 2.6.11 took **118.72 ms**. EGCL used 23.4% to 26.2% less elapsed
time than SBCL across six paired groups. The two printer changes account
for 73 of the 79 ms saved in this order of experiments.

![Elapsed time as each change is added](equal-keys.svg)

[Timed requests](equal-keys-times.csv) · [Separate hardware counters](equal-keys-counters.csv) · [Workload](workloads/hash/run.lisp)

## Building the keys

Every insertion, lookup and removal formats a number and concatenates it
with `"key-"`. That makes **500,000 calls to `PRINC-TO-STRING`**. Most of
the time saved came from making those calls cheaper.

| Cumulative change | Median ms | Mean ms | Median CPU ms | Mean instructions (M) | Mean calls (M) |
|---|---:|---:|---:|---:|---:|
| EGCL baseline (`main`) | 167.27 | 170.32 | 162.75 | 1,596.5 | 17.96 |
| Decimal fixnum path (`guard`) | 130.24 | 133.00 | 126.51 | 1,397.7 | 15.95 |
| Direct digit storage (`printer`) | 94.28 | 98.83 | 92.71 | 1,158.4 | 10.97 |
| New string hash (`candidate`) | **88.07** | **92.48** | **86.20** | 1,067.8 | 10.08 |
| SBCL | 118.72 | 122.89 | 117.50 | 867.5 | 12.28 |

In separate instruction profiles, `%OBJECT-TEXT`, `%ATOM-TEXT` and
`PackedString::new` accounted for 319 of 1,678 baseline samples. None
of the 1,741 samples in the final build landed in these functions.

1. **Dispatch.** For ordinary decimal fixnums, `%PRINC-TO-STRING` now
   calls `%INTEGER-TEXT` directly. The old path tested the integer in
   both `%OBJECT-TEXT` and `%ATOM-TEXT`. Pretty printing still honors
   custom dispatch. Radix printing and other bases retain their usual paths.
2. **Storage.** The integer helper already produced ASCII digits. The
   allocator now writes them into the final mutable character string,
   skipping a temporary packed string and a copy. The result remains fresh
   and writable with non-ASCII characters. A full thread buffer can retry
   under the heap lock, and a full nursery can still use boxed storage.
3. **Hashing.** A better distribution reduces bucket walks and the number
   of calls to `EQUAL` on strings with different contents.

## Why decimal suffixes collided

Starting from the string length, EGCL multiplied the running hash by nine
and added each character code modulo 2³². For `"key-19"` and `"key-20"`,
the increment in the tens place contributed 9 and the units place lost 9.
Both keys hashed to 10,261,902. Growing the table cannot separate keys
with the same full hash.

Both the native helper and Lisp fallback now multiply by 137. This odd
multiplier exceeds the ASCII range. It also spread the keys well across
the low bits used by power-of-two tables. In a second sweep over all
175,760 strings of the form `NAME-` plus one digit and three uppercase
letters, 137 gave 175,760 distinct hashes, up from 8,837 with nine.
Collisions remain possible, so the table still checks equality.

| After inserting 200,000 keys | ×9 | ×137 |
|---|---:|---:|
| Distinct full hashes | 133,782 | 200,000 |
| Occupied buckets out of 262,144 | 100,204 | 156,443 |
| Longest chain | 10 | 5 |

We checked all 200,000 `SXHASH` results from each build against the
recurrence. Replaying the [table's chain order](../../lisp/hash-tables.lisp)
with these hashes gives the counts below. The replay starts at eight
buckets, doubles when full and reverses the chains during growth.
These are model counts. The time and instruction measurements are from
the running programs.

| Operation | Entries visited ×9 | Entries visited ×137 | EQUAL checks ×9 | EQUAL checks ×137 |
|---|---:|---:|---:|---:|
| Insert | 181,769 | 108,224 | 93,565 | 0 |
| Look up | 373,970 | 248,564 | 293,565 | 200,000 |
| Remove | 153,906 | 120,135 | 131,138 | 100,000 |
| **Total** | **709,645** | **476,923** | **518,268** | **300,000** |

String `SXHASH` values change with this build. Primitive version 78
requires rebuilding older images and FASLs.

## Isolating the table work

The controls build two vectors of keys before timing. Each insertion
uses a string from the first vector. Lookups and removals use the second
vector so equal strings still have different identities. The lookup-only
control also builds the table before timing.

| Timed work | EGCL baseline | EGCL with all changes | SBCL |
|---|---:|---:|---:|
| Insert, look up and remove with prebuilt keys | 56.13 ms | 51.00 ms | 48.53 ms |
| 200,000 successful lookups only | 20.05 ms | 18.24 ms | 20.34 ms |

The combined prebuilt workload still favors SBCL. On lookups alone,
EGCL retired 187.5 million instructions, down from 227.0 million, and
took less time than SBCL in all four groups. Prebuilding the keys changes
the live data and collection schedule, so subtracting these timings from
the full run would give a misleading price for key construction.

In separate lookup profiles, 169 of 826 baseline instruction samples
landed in `%EQUAL`, compared with 120 of 762 after the change. The full
application profile still shows substantial work in `%PUT-UNLOCKED`
and `%GROW` (292 of 1,741 samples combined).

The independent [access log workload](workloads/log/run.lisp) passed
its client and status checks. After 152 warmups on CPU 5, eight timed
requests per build gave medians of 281.06 ms before and 280.88 ms after.
We also collected two counter requests per build. The builds promoted
different sets of functions, so this comparison establishes no speedup.

## Measurement

On 22 December 2026 we used the [scoreboard harness](scoreboard.py) on a
shared Linux x86-64 Intel Core Ultra 7 255H. Each hash group used fresh
processes pinned to the same performance core, alternating CPUs 2 and 3
between groups. The order rotated within each group. EGCL used the default
bundled build and automatic T2 promotion. Both Lisps ran without init
files and with default heap settings. Other checks ran on separate cores.

The full workload (`hash`) ran in six groups with 12 warmups, 15 timed
requests and five separate counter requests per process. The prebuilt
controls (`ready` and `lookup` in the CSVs) each ran in four
groups with 15 timed requests and three counter requests per process,
after 15 warmups for the combined control or 48 for lookup alone. We
checked the sum of 19,999,900,000 and, where applicable, the remaining
100,000 entries. Installed T2 code stayed stable during timing and
counting. The application reached T2 in each EGCL run.

Medians summarize the group medians. The range above uses the relative
times within each group. Means include every accepted request, including
collection pauses. CPU time covers the application thread. Counters
cover user-mode instructions and near calls on that thread. Separate
profiles used precise instruction samples and stable T2 code. We excluded
an interrupted group and repeated profiles that saw late promotions.

We recorded 30 additional requests each on the baseline and final builds.
Neither reported a deoptimization or dropped events. GC move events averaged
23.53 ms per baseline request and 22.03 ms per final request. That difference is small
relative to the 79 ms improvement. The [full scoreboard](README.md)
remains a separate measurement.
