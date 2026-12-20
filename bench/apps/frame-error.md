# Squared error between two images

20 December 2026 · [Lisp source](frame-error.lisp) · [90 observations](frame-error-trials.csv)

T2 now inlines a small multiplication function in a loop that reads
two arrays. The warmed image test retired **50% fewer instructions**
and made **97% fewer calls**. Across two launches, elapsed time fell
47–51% compared with EGCL at [`db45f55c`](https://github.com/atgreen/evergreen/commit/db45f55ca58060ef2307526c4d775750c9c9d29e).

![Two launches of the image comparison on the same core](frame-error.svg)

| Implementation | Instructions | Calls | Launch A, ms (range) | Launch B, ms (range) |
|---|---:|---:|---:|---:|
| EGCL before inlining | 167.7 M | 2.16 M | 20.5 (19.7–27.5) | 23.2 (18.6–25.3) |
| EGCL with checked multiplication | 83.8 M | 0.062 M | 10.1 (7.6–14.4) | 12.3 (9.3–12.9) |
| SBCL 2.6.11 | 266.8 M | 12.65 M | 33.9 (31.0–50.7) | 40.3 (33.3–42.0) |

Each request compares 64 pairs of 32,768 grayscale samples. For each
pair, the program squares the difference between corresponding samples
and sums the squares. It verifies the exact total of 354,877,440 every
time. All three builds use the same undeclared Lisp source.

## What changed inside the loop

SBCL calls two checked array readers, generic subtraction, `SQUARE` and
generic addition. Its 31-byte `SQUARE` calls generic multiplication.
The earlier EGCL code already optimized the array reads. It still called
`SQUARE` once per sample, over two million times per request.

The new T2 code checks the current definition of `SQUARE` and computes
the product in a scratch register. On the measured path RBX holds the
tagged difference. One shift removes one tag factor, so the result of
IMUL is already tagged. The overflow branch and binding check share a
cold exit to the original T1 call.

```asm
cmp    %r11,%rax       # Does the binding still match?
jne    resume_call
mov    %rbx,%rax
sar    $1,%rax
imul   %rbx,%rax
jo     resume_call
```

The successful product is a fixnum. Propagating that fact to the next
addition removed one more test and branch per sample, about 4.2 million
instructions per request. Both EGCL builds recorded zero exits in the
warmed diagnostic requests. Separate tests force overflow, other numeric
types, a type error with a restart, and a changed function definition.

## Reproduce

Use the [scoreboard prerequisites](scoreboard.md). The host was shared.
Both launches used CPU 5, reversed process order between launches and
rotated measurement order within each launch. Each engine ran six
counter trials and nine separate timing trials per launch. The harness
checks that EGCL has installed T2 for FRAME-ERROR and that the installed
bodies stay fixed during measurement.

```sh
python3 bench/apps/polygon.py build/frame-a "$parent" "$candidate" --cpu 5 --workload frame-error
python3 bench/apps/polygon.py build/frame-b "$parent" "$candidate" --cpu 5 --workload frame-error --reverse
```
