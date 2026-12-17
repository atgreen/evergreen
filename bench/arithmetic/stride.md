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
