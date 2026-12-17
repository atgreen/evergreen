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
