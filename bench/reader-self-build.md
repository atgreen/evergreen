# String literal decoding during a cold self-build

Linux x86-64, Intel Core Ultra 7 255H, CPU 4. A is 47c89feaa,
B adds the growing string buffer. In each checkout, create a cold
image and save the expanded input in a shared empty directory.
Set V to a or b and D to the absolute directory name.

```sh
compiler/bootstrap/build-cold.sh "$D/$V.cold" "$D/$V.lisp"
```

From B, run both readers on the same 2,770,903-byte input. Each
compiler includes its own embedded library sources. Check repeatability
against that compiler's first output. Separately, tests/selfhost/rebuild.sh
checks the cross image and two self-builds on matching source.

```sh
i=0
for v in a b b a a b b a a b b a a b; do
    i=$((i+1))
    /usr/bin/time -f "$v %U %S %M" taskset -c 4 target/release/egcl-bootstrap \
        --rebuild-cold "$D/$v.cold" "$D/a.lisp" "$D/run$i" || exit 1
    if [ "$v" = a ]; then ref=1; else ref=2; fi
    cmp "$D/run$ref" "$D/run$i" || exit 1
done
```

Median CPU time (user plus system) fell from 5.70 to 4.41 seconds.
The median paired B/A ratio was 0.781 (observed range 0.726–0.810).
Median maximum RSS fell from 427,076 to 319,824 KiB. The self-build
reads unusually long literals containing embedded Lisp source, so
ordinary application builds may see a smaller effect.

```text
reader user_s system_s max_rss_KiB
a 5.45 0.29 427080
b 4.26 0.23 320020
b 4.01 0.25 319820
a 5.53 0.34 427116
a 5.40 0.31 426980
b 4.23 0.23 318308
b 4.18 0.23 319872
a 5.28 0.29 427124
a 5.27 0.32 426940
b 4.28 0.25 319824
b 4.08 0.21 319824
a 5.42 0.28 427044
a 5.30 0.30 427076
b 4.04 0.20 319948
```
