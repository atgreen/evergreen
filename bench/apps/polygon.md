# When polygon coordinates change type

20 December 2026 · [Lisp source](polygon.lisp) · [90 observations](polygon-trials.csv)

After switching from integer to double coordinates, EGCL retired **64% fewer
instructions** and **54% fewer calls**. SBCL still used 24% fewer instructions
than the new EGCL. The machine was shared and timing varied across launches.

![Elapsed medians for polygon coverage after switching to doubles](polygon.svg)

| Warmed implementation | Instructions | Calls | Launch A, ms (range) | Launch B, ms (range) |
|---|---:|---:|---:|---:|
| EGCL at `37fcb6c0` | 1,350 M | 12.51 M | 76.7 (75.5–143.8) | 100.0 (76.0–158.3) |
| EGCL with adaptive double arithmetic | 486 M | 5.75 M | 23.2 (22.3–24.0) | 45.4 (22.3–45.6) |
| SBCL 2.6.11 | 370 M | 6.62 M | 22.1 (20.0–23.4) | 38.1 (22.0–38.4) |

Each request rasterizes a convex polygon on twelve 128 × 128 grids.
Every pass checks the covered area of 6,144 pixels. The integer pass
warms the same functions used later for subpixel sampling. Measurement
starts after the switch and the second T2 installation of `ORIENTATION`.
Both EGCL builds reported zero exits in each warmed diagnostic request.

The first T2 version assumed fixnum operands. After eight misses, both
builds returned to T1 and collected fresh samples. The old worker
ignored evidence for doubles at that operation. Its replacement took
1,094 bytes. The new worker emitted 699 bytes with five scalar double
subtractions and two multiplications. A guard failure or floating-point
trap restores the original inputs and resumes in T1. SBCL's 146-byte
function called generic arithmetic seven times. These differences
describe one function. The table measures the entire coverage request.

## Reproduce on Linux x86-64

Follow the [scoreboard setup](scoreboard.md). Use regular bundles built
from main at `37fcb6c0` and the revision containing this report. Set
`PARENT` and `CANDIDATE` to those binaries. Each launch rotates the three
engines on CPU 4 for six counter passes and nine unprofiled timings.
Launch B reverses the initial order. The table uses median counter
values rounded to the same precision across the two launches.

```sh
python3 bench/apps/polygon.py "$TMPDIR/grid-a" "$PARENT" "$CANDIDATE" --cpu 4
python3 bench/apps/polygon.py "$TMPDIR/grid-b" "$PARENT" "$CANDIDATE" --cpu 4 --reverse
```
