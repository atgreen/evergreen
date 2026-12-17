# Odd-index vector reduction on Linux x86-64

The default EGCL compiler promotes a loop starting at index 1 and
stepping by 2 over a 513-element vector. Each pass sums 256 elements.
EGCL before is 995c7d2bd. SBCL 2.6.10-1.fc44 uses speed 3, safety 1 and debug 0.
The typed cases add matching layout, fixnum counter and accumulator
declarations and assert fixnum elements on SVREF. There is no claim
that the result fits a fixnum on the undeclared runs.

Run from the repository root with OLD and NEW pointing to ordinary
release binaries. The driver checks the result and tier in each pair.

```sh
for kind in vector octets; do
    for base in "$OLD" sbcl; do
        taskset -c 4 python3 bench/arithmetic/local.py "$base" "$NEW" \
            --default-promotion --cpu --pairs 11 --stride "$kind" --iterations 2400000
    done
    taskset -c 4 python3 bench/arithmetic/local.py sbcl "$NEW" \
        --default-promotion --cpu --pairs 11 --stride "$kind" --iterations 4600000 --typed
done
```

Intel Core Ultra 7 255H. Median process CPU ns per visited element,
including the driver. The final column gives a bootstrap interval for
the median paired new/baseline ratio. Each row uses fresh processes.
Intervals describe run variation within that pair of processes and
exclude code placement uncertainty.

| Access | Baseline | Baseline ns | New EGCL ns | Ratio (95% interval) |
|---|---|---:|---:|---:|
| SVREF | EGCL before | 1.476 | 1.418 | 0.962 (0.959–0.970) |
| SVREF | SBCL | 0.698 | 1.401 | 2.008 (1.989–2.037) |
| Typed SVREF | SBCL | 0.256 | 1.265 | 4.942 (4.920–4.965) |
| Byte AREF | EGCL before | 1.484 | 1.397 | 0.942 (0.939–0.950) |
| Byte AREF | SBCL | 1.539 | 1.399 | 0.910 (0.837–0.912) |
| Typed byte AREF | SBCL | 1.048 | 1.270 | 1.210 (1.207–1.226) |

The automatically installed SVREF body now loads directly from
`0x9(%rdi,%rsi,4)` after the loop comparison and register reloads.
The byte AREF path uses a byte load after shifting the tagged index.
The generic loop test and checked counter increment still cost work.

## Simplifying the counter and loop test

Repeat the commands above with OLD built from 1cc6c3217 and NEW
including the induction pass. The same CPU, declarations and sampling
method apply. Each SBCL row compares matching source variants.

| Read | Baseline | Baseline ns | New EGCL ns | Ratio (95% interval) |
|---|---|---:|---:|---:|
| SVREF | EGCL before | 1.393 | 0.888 | 0.639 (0.632–0.641) |
| SVREF | SBCL | 0.685 | 0.890 | 1.298 (1.285–1.304) |
| Typed SVREF | SBCL | 0.256 | 0.973 | 3.805 (3.803–3.821) |
| Byte AREF | EGCL before | 1.398 | 0.909 | 0.653 (0.644–0.654) |
| Byte AREF | SBCL | 1.536 | 0.908 | 0.592 (0.587–0.592) |
| Typed byte AREF | SBCL | 1.048 | 0.910 | 0.866 (0.860–0.918) |

The automatically promoted loops compare registers directly and add
4 to the tagged index for a stride of 2. From the poll through the
backedge, the fast path has no helper calls or frame accesses. The
untyped SVREF loop still checks the element tag and accumulator
overflow. Typed SVREF remains the largest gap in these measurements.

## Propagating the increment result to a declared index

Repeat the typed vector command with OLD (a91389ac) in place of
sbcl, then with sbcl. The counter declaration used to emit a TEST
and JNE after the immediate ADD. Both disappear when the fixnum pass
sees the selected ADD. The element test and overflow branch remain.

| Read | Baseline | Baseline ns | New EGCL ns | Ratio (95% interval) |
|---|---|---:|---:|---:|
| Typed SVREF | EGCL before | 0.980 | 0.847 | 0.866 (0.803–0.904) |
| Typed SVREF | SBCL | 0.256 | 0.847 | 3.305 (3.288–3.308) |

## Sharing the index across recovery homes

With OLD built at c78edb5b2 and NEW forwarding the index through
the comparison, the typed loop changes from

```asm
mov %rsi,%rdx
cmp %r8,%rdx
jge exit
mov 0x9(%r9,%rsi,4),%rdi
```

to

```asm
cmp %r8,%rsi
jge exit
mov 0x9(%r9,%rsi,4),%rdi
```

Use the same 11 pairs on CPU 4 with OLD as the baseline for all
rows. Use 2600000 outer iterations for both T2 variants. For the T1
control replace --default-promotion with --t1 and use 650000. The
placement probe adds `(when (null v) (return-from stride 0))` after
the function declaration on both builds. That moves the typed
comparison from offset 0x1d6 to 0x24e in NEW and changes the entry
path too. The machine was also running validation during sampling.

| Read | Old ns | New ns | Ratio (95% interval) |
|---|---:|---:|---:|
| T1 SVREF | 2.098 | 2.129 | 1.016 (0.978–1.380) |
| SVREF | 0.853 | 0.837 | 0.982 (0.977–0.992) |
| Typed SVREF | 0.852 | 0.844 | 0.990 (0.989–0.994) |
| SVREF with entry test | 0.861 | 0.858 | 0.995 (0.991–1.002) |
| Typed SVREF with entry test | 0.860 | 0.855 | 0.994 (0.991–0.996) |
| Byte AREF | 0.861 | 0.842 | 0.977 (0.976–1.219) |
| Typed byte AREF | 0.866 | 0.841 | 0.972 (0.970–1.065) |

One instruction disappears on each trip. The typed SVREF advantage
is small in both placements. The measurements leave the effect on
byte reads and the second untyped SVREF placement unresolved.

## Cost of the driver's special-variable read

The original MANY-STRIDE evaluates `*xs*` on every call to STRIDE.
On 576d91c1f, Linux perf instruction sampling with JIT names in
the typed SVREF run attributed 43% of samples to STRIDE, 14% to
%EQUAL-HASH and 11% to %GETHASH-UNLOCKED. Checking whether every
bound symbol was a keyword required package lookups. The new Lisp
reader of symbol values consults the live cell first. It still
recognizes unbound keywords and handles adoption into KEYWORD.

Use the commands above with OLD at 576d91c1f, 3600000 outer
iterations, and both OLD and sbcl as baselines for the typed
and undeclared runs. CPU 4, 11 pairs per row. Validation also ran
on this machine. Timing includes the driver and entry guards.

| Read | Baseline | Baseline ns | New EGCL ns | Ratio (95% interval) |
|---|---|---:|---:|---:|
| SVREF | EGCL before | 0.839 | 0.412 | 0.490 (0.487–0.492) |
| Typed SVREF | EGCL before | 0.844 | 0.410 | 0.486 (0.485–0.487) |
| Byte AREF | EGCL before | 0.842 | 0.423 | 0.502 (0.499–0.505) |
| Typed byte AREF | EGCL before | 0.844 | 0.431 | 0.511 (0.463–0.511) |
| SVREF | SBCL | 0.688 | 0.408 | 0.594 (0.590–0.597) |
| Typed SVREF | SBCL | 0.256 | 0.412 | 1.609 (1.602–1.617) |
| Byte AREF | SBCL | 1.540 | 0.428 | 0.278 (0.277–0.278) |
| Typed byte AREF | SBCL | 1.048 | 0.431 | 0.411 (0.377–0.411) |

For the typed SVREF control, add `--lexical-vector` and use 4700000
iterations with OLD and NEW. This reads the special once before
the outer loop and passes the local vector on every call. The CPU
medians were 0.338 and 0.337 ns per element, ratio 0.992
(0.984–1.006). With the original driver, `--t1` in place of
`--default-promotion` and 900000 iterations, medians were 3.127
and 2.572 ns, ratio 0.823 (0.816–0.828). These controls locate
the large improvement in repeated symbol access in the driver.
They give no evidence of a faster inner vector loop.

## Rotating a proven comparison

With the faster symbol access on both sides, use the original driver
and 4100000 iterations for 11 pairs on CPU 4. The old build is
836a96c1. Both releases use default promotion. The second placement
adds the same early NIL return as the index-copy experiment.
Intervals summarize within-run variation on a shared workstation.

| Read | Old ns | New ns | Ratio (95% interval) | Second placement ratio (95% interval) |
|---|---:|---:|---:|---:|
| SVREF | 0.412 | 0.394 | 0.957 (0.936–0.963) | 0.955 (0.952–0.961) |
| Typed SVREF | 0.410 | 0.392 | 0.955 (0.951–0.960) | 0.945 (0.944–0.947) |
| Byte AREF | 0.424 | 0.417 | 0.984 (0.982–0.987) | 0.970 (0.968–0.977) |
| Typed byte AREF | 0.431 | 0.412 | 0.957 (0.955–0.961) | 0.961 (0.957–0.973) |

With --t1 and 720000 iterations, typed SVREF measured 2.573 versus
2.572 ns, ratio 0.999 (0.995–1.001). At 4800000 iterations with
automatic promotion, typed SVREF measured 0.387 ns versus SBCL's
0.256 ns, ratio 1.514 (1.512–1.515). Both use a backward JL.
EGCL also tests a GC poll byte on every trip.

The earlier experiment before the symbol access change was mixed.
The four original placement ratios in table order were 1.021,
0.956, 1.046 and 1.014. Timing the driver alongside the kernel
makes small gains sensitive to both code layout and other work.

### Hoisting repeated LENGTH

Use the same machine and driver with a lexical vector and a fresh
`(< i (length v))` test on every trip. For example, with the previous
binary built from 84791268e and the candidate in the second position,

```sh
taskset -c 4 python3 bench/arithmetic/local.py OLD NEW --default-promotion \
  --stride vector --repeat-length --lexical-vector --cpu --pairs 11 --iterations 3500000
```

Repeat with `--typed`, with `--stride octets`, and with SBCL 2.6.10
as OLD. Median process CPU ns per visit and paired candidate/old
95% intervals follow. The SBCL column comes from separate pairs.

| Read | Old | New | New/old | SBCL | New/SBCL |
|---|---:|---:|---:|---:|---:|
| SVREF | 1.556 | 0.321 | 0.208 [0.190, 0.209] | 1.513 | 0.212 |
| Typed SVREF | 1.452 | 0.316 | 0.219 [0.203, 0.220] | 0.249 | 1.270 |
| Byte AREF | 1.726 | 0.344 | 0.199 [0.193, 0.200] | 2.505 | 0.137 |
| Typed byte AREF | 1.568 | 0.344 | 0.220 [0.219, 0.262] | 1.054 | 0.326 |

The x86-64 loop keeps the length in a register and ends with the poll,
`cmp %r8,%rsi` and `jl` back to the body. Typed SVREF still takes 27%
more CPU than SBCL. Shifting the typed vector helper with an early NIL
return gave 0.208 [0.201, 0.209] against old EGCL. The T1 control
gave 1.0001 [0.9997, 1.0003]. These are short loop bodies with 256
visits per call. The benefit depends on repeating the length test.
