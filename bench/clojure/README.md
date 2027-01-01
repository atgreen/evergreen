# Comparing egclj and ClojureNative

Run the following from the repository root with Python 3, Java and a
[ClojureNative installation](https://book.jank-lang.org/getting-started/01-installation.html).
Both scripts accept `--cljn PATH` and look for `cljn` or `jank` by default.
The JVM reference comes from the checksummed jars in
[accept.py](../../tests/languages/accept.py).

```sh
make egclj
python3 tests/languages/clojure-coverage.py --out build/clojure
python3 bench/clojure/compare.py --out build/clojure/scripts.jsonl
python3 bench/clojure/compare.py --report build/clojure/scripts.jsonl
```

Use `--evergreen-only` on the first Python command to require all probes
to match the JVM in all three Evergreen modes without installing
ClojureNative. Use `--inventory-only` to regenerate just the pinned
inventory of namespaces, names,
kinds and argument counts. A plus means a variadic signature and a dash
means no signature metadata. These counts include host-specific entries.
The 11 functions in the deprecated `clojure.parallel` come from top-level
source declarations because loading that namespace requires jsr166y.
An inventory change fails the checksum check and needs review.

## Indexed sequence comparison

Run the two groups against the same pinned suite as the full comparison.

```sh
python3 tests/languages/clojure-suite.py --cljn jank --names clojure.core-test.keep clojure.core-test.map-indexed
```

On Linux x86-64, Evergreen matched JVM Clojure 1.12.5 in all three
modes. ClojureNative build `6dee92db4ee9` passed the 14 assertions in
`map-indexed`. Its `keep` group reported an error at
`(sequence xf [1 :drop 3])` because that build lacks the two-argument
`sequence`. Evergreen passed all 52 assertions in that group. This
comparison exits nonzero on the ClojureNative error.

## First sample of behavior

[Raw cases](results/689480452-cases.jsonl) at `689480452` compare the same
28 programs with JVM Clojure 1.12.5. Each program runs in a fresh process.
Evergreen has to match on all three tiers. The cases cover 23 public
names at 24 signatures plus four reader or control-flow checks. The
full inventory contains 1,092 public entries across 36 namespaces and
1,275 declared signatures. A passing example checks only that example.

| Outcome | Count | Examples |
| --- | ---: | --- |
| Both passed | 15 | Threading, nested updates, string joining |
| Evergreen alone passed | 2 | Addition across the signed 32-bit boundary, Unicode ideographic space in `blank?` |
| ClojureNative alone passed | 10 | Character and discard syntax, `for`, three-argument `into`, set union |
| Neither passed | 1 | `clojure.edn/read-string` |

Each JSON record includes the source, expected output and actual results.
The probe command reports all disagreements. It fails on a broken reference
or inventory. Use the named Evergreen regression tests for the required
behavior of implemented features.

## Same 28 programs after closing the initial gaps

[Raw cases](results/84b9dd977-cases.jsonl) at `84b9dd977` use the same
inputs, reference and ClojureNative binary. Evergreen passed all 28 on
each tier, up from 17. ClojureNative passed 25. Both passed 25 and only
Evergreen passed the other three (integer addition, Unicode whitespace
and EDN). No example passed only on ClojureNative or failed on both.
These programs guided the changes. Use independent suites to measure
how well the behavior generalizes.

## Expanded examples at `b6b909717`

The [71 programs and outputs](results/b6b909717-cases.jsonl) retain
the original 28 and add 43. The [evidence index](results/b6b909717-evidence.tsv)
covers every public name in the inventory. The programs exercise 46 of
1,092 names and 62 of 1,275 declared argument counts. Five more programs
exercise reader syntax or special forms. The index shows `untested`
where these programs provide no evidence. A row with two outcomes
has multiple examples with different results. Even a passing row
only establishes the behavior of its listed examples.

| Comparison with JVM Clojure 1.12.5 | Programs |
| --- | ---: |
| Both passed | 62 |
| Evergreen alone passed on all three tiers | 9 |
| ClojureNative alone passed | 0 |
| Neither passed | 0 |

Three ClojureNative results differed in value. The previous integer
addition and Unicode whitespace differences remain. For
`(abs -9223372036854775808)` it printed `9223372036854775808N`.
JVM Clojure and Evergreen returned the original signed long.

Three programs could not use `clojure.edn`, `var-set` or `set!` on
this ClojureNative build. Three more could not resolve `Throwable` in
a catch clause. Those programs leave the underlying failure behavior
of `case`, `juxt` and `assert` on ClojureNative undetermined. The
successful calls to all three matched.

The table and raw files cover the first run. A repeat with improved
error capture gave the same outcomes except for one 30-second timeout
on ClojureNative's `get-in` example during high machine load. The same
program returned `nil` when rerun alone under the original limit.
The repeat also showed that ClojureNative's exit 1 for `var-set`
reported an unimplemented function on standard output.

Use the probe command at the top with the runner in this revision.
The tested executable came from `b6b909717` and has SHA-256
`5161bea76d300ce5b83d74fb9b02cd8f780dc246fd67cd9cfb3f6e7a8ef4fbf1`.
The ClojureNative executable is the same build as the original 28 cases.
The independent suite below covers a much broader set of programs.

## Expanded examples at `c6a2231ea`

The [132 programs and outputs](results/c6a2231ea-cases.jsonl) retain the
first 71 examples with identical outcomes. The [evidence index](results/c6a2231ea-evidence.tsv)
now records examples for 81 of 1,092 public names and 123 of 1,275
declared argument counts. Five examples cover reader syntax or special
forms. A passing example covers only that input.

| Comparison with JVM Clojure 1.12.5 | Programs |
| --- | ---: |
| Both passed | 116 |
| Evergreen alone passed on all three tiers | 16 |
| ClojureNative alone passed | 0 |
| Neither passed | 0 |

Of the 61 new examples, 54 passed on both implementations. The same
ClojureNative build as above reported unimplemented `ref` on two examples,
`sync` on four and `agent` on one. The `sync` errors occurred during macro
expansion, so those results tell us nothing about how the operations
inside the transaction would behave.

Run the probe command above with this revision of the runner. The
Evergreen binary came from `c6a2231ea` and has SHA-256
`9730528d59b8b9c25b62164a552cc2e8692880a87ffe02e9897a85137cd0ab66`.

## Independent cross-dialect suite

The [per-namespace results](results/b2078a285-suite.tsv) compare egclj
`b2078a285` with the same jank package as the measurements below. The
[upstream suite](https://github.com/jank-lang/clojure-test-suite/tree/190712e94e1b5c8d26dc11229817a0e759b97831)
has 369 test namespaces and two support files at this pin. JVM Clojure
1.12.5 ran all 373 tests and 10,466 assertions. To repeat the comparison
on the current checkout, run the following after `make egclj`.

```sh
python3 tests/languages/clojure-suite.py --all --cljn jank
```

The command writes diagnostics to `build/clojure/suite.jsonl` and exits
nonzero for any incomplete result. The table combines two runs with
identical namespace lists and JVM counts. ClojureNative ran with its own
test library. Evergreen ran separately after fixing its
[test adapter](../../tests/languages/README.md#native-clojure).
The adapter forces guarded tests to run, so missing names produce errors.
It supports only a subset of the upstream portability helpers. These
results measure the ability to run whole test namespaces. A single
unsupported helper can block many assertions.

| Outcome across the same 369 namespaces | Both | Evergreen only | ClojureNative only | Neither |
| --- | ---: | ---: | ---: | ---: |
| Passed with matching JVM counts | 30 | 7 | 227 | 105 |

| Runtime | Passed | Errors | Failed checks or reported errors | Count differences | Skipped | Timed out |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Evergreen (each of auto, t1, t2) | 37 | 330 | 2 | 0 | 0 | 0 |
| ClojureNative | 257 | 44 | 42 | 15 | 11 | 0 |

The three Evergreen modes agreed on every status. The passing namespaces
contain 862 reference assertions for Evergreen and 6,056 for ClojureNative.
No partial namespace gets credit. Reader conditionals can select different
checks even with equal counts. Errors include unsuccessful processes,
diagnostics and missing summaries. The next column counts completed
summaries that report failed checks or errors. For example, Evergreen
accepted `(keyword "abc" nil)` and omitted the name in `(meta #'inc)`.
ClojureNative failed the empty namespace check in `(symbol "" "hi")`.
Its `future` test missed a five-second deadline on this shared machine.

### Paired rerun at `f7c942bc4`

The [new matrix](results/f7c942bc4-suite.tsv) records one paired run at
`f7c942bc4` with four workers, the same upstream revision, JVM jars and
ClojureNative binary. Each Evergreen mode passed 118 namespaces with
4,250 reference assertions, retaining all 37 earlier passes. All modes
agreed on every status. The forced T2 trace reported no fallback.
ClojureNative matched its earlier status for each namespace.

| Outcome across the same 369 namespaces | Both | Evergreen only | ClojureNative only | Neither |
| --- | ---: | ---: | ---: | ---: |
| Passed with matching JVM counts | 94 | 24 | 163 | 88 |

| Runtime | Passed | Errors | Failed checks or reported errors | Count differences | Skipped | Timed out |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Evergreen (each of auto, t1, t2) | 118 | 247 | 0 | 4 | 0 | 0 |
| ClojureNative | 257 | 44 | 42 | 15 | 11 | 0 |

Evergreen completed the `letfn`, `loop`, `+` and `-` namespaces.
ClojureNative exited on signal 11 in both arithmetic namespaces on this
machine. Evergreen still lacked `find` and `sorted-map` at this revision.
The native tests for `boolean?`, `double`, `int` and `long` ran fewer
assertions than the JVM. None counted as passes. Namespace totals
measure end-to-end test execution, not the fraction of public APIs implemented.

### Paired rerun at `6fc160228`

The [matrix](results/6fc160228-suite.tsv) uses five workers, the same
369 namespaces, JVM 1.12.5 and the same ClojureNative binary. All three
Evergreen modes agreed on every status. Each retained all 118 earlier
passes and added 70. ClojureNative retained the same status on every
namespace. The passing namespaces cover 5,863 of 10,466 reference
assertions for Evergreen and 6,056 for ClojureNative. These totals
exclude every partially passing namespace.

| Outcome | Both | Evergreen only | ClojureNative only | Neither |
| --- | ---: | ---: | ---: | ---: |
| Passed with matching JVM counts | 142 | 46 | 115 | 66 |

| Runtime | Passed | Errors | Failed checks or reported errors | Count differences | Skipped | Timed out |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Evergreen (each of auto, t1, t2) | 188 | 175 | 1 | 5 | 0 | 0 |
| ClojureNative | 257 | 44 | 42 | 15 | 11 | 0 |

Evergreen passed `make-array`, `into-array` and `next`. The `contains?`
tests found invalid keys that returned false instead of throwing.
`boolean?`, `byte`, `double`, `int` and `long` had count differences.
No forced T2 fallback was reported. The tested egclj binary had SHA-256
`747124878939b13659fe87bdf9d48da1c86b54f4e4c996cd6bb6bfd0ea0bf899`.

Run these commands separately. The first returns nonzero while gaps
remain. The second checks each namespace and its JVM counts against
the frozen baseline before producing the table.

```sh
python3 tests/languages/clojure-suite.py --all --jobs 5 --cljn jank
python3 bench/clojure/suite_table.py build/clojure/suite.jsonl --out build/clojure/suite.tsv
```

### Evergreen rerun at `2394bc97b`

The [Evergreen results](results/2394bc97b-evergreen.tsv) use the same
369 upstream namespaces and JVM 1.12.5. All three modes agreed on each
status. The 216 complete namespaces include all 188 from the last paired
run and cover 6,301 of 10,466 reference assertions. The 28 additions
cover bit operations, printing, records, protocols, types and `contains?`.
This sweep ran Evergreen alone.

| Upstream group | Passed | Execution errors | Count differences |
| --- | ---: | ---: | ---: |
| clojure.core | 201 | 145 | 5 |
| clojure.string | 12 | 2 | 0 |
| clojure.set | 3 | 0 | 0 |
| clojure.edn | 0 | 1 | 0 |
| Total | 216 | 148 | 5 |

The five count differences remain in `boolean?`, `byte`, `double`, `int`
and `long`. No timeouts, skips or forced T2 fallbacks were observed.
The egclj binary had SHA-256
`0608fa0fb07fdfc11955da4906f41bd8d4b498f806a03f9d67b5c99dc09611a3`.
To repeat a full sweep with the current runner, use the following
commands. The runner writes both files before returning nonzero for
the remaining gaps.

```sh
make egclj
python3 tests/languages/clojure-suite.py --all --jobs 6 \
  --out build/clojure/all.jsonl --table build/clojure/all.tsv
```

### Paired rerun at `3e68e86f8`

The [paired results](results/3e68e86f8-suite.tsv) use the two commands
under `6fc160228` with five workers, the same ClojureNative build and
JVM Clojure 1.12.5. All three Evergreen modes agreed on every namespace.
They retained all 188 passes from that paired run and added 41.
ClojureNative's status stayed the same on all 369 namespaces.

| Outcome | Both | Evergreen only | ClojureNative only | Neither |
| --- | ---: | ---: | ---: | ---: |
| Passed with matching JVM counts | 169 | 60 | 88 | 52 |

| Runtime | Passed | Execution errors | Failed checks or reported errors | Count differences | Skipped | Timed out |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Evergreen (each mode) | 229 | 134 | 0 | 6 | 0 | 0 |
| ClojureNative | 257 | 44 | 42 | 15 | 11 | 0 |

Passing namespaces include 6,667 of 10,466 reference assertions for
Evergreen and 6,056 for ClojureNative. A namespace earns one pass
regardless of its size. For example, Evergreen passed all 33 assertions
in `alength` and could not run the 15 in `abs`. ClojureNative passed
`abs` and returned 0 for `(alength (identity nil))`, where the JVM and
Evergreen threw. Neither total credits partial results.

Evergreen's six count differences include the previous five plus
`juxt`. Its 13 executed assertions passed. The remaining assertion
checks `((juxt nil))` only under `:clj`, `:cljs` or `:cljr`.
The [local check](../../tests/languages/clojure-numbers.py) verifies
the exception separately. No forced T2 fallback was recorded.
The tested egclj SHA-256 was
`fa5c3d25d566fc69d629f347a1abd25d125d6d7635237b1da4049254f72e3b1b`.

### Evergreen rerun at `ed5b9dbc2`

The [full Evergreen sweep](results/ed5b9dbc2-evergreen.tsv) retained
every pass from `2394bc97b` and added 25. All three modes matched each
other on all 369 namespaces. Complete groups cover 7,210 of 10,466
reference assertions. Partial groups earn no credit in this total.

| Upstream group | Passed | Execution errors | Count differences | Assertions in passing groups | JVM assertions |
| --- | ---: | ---: | ---: | ---: | ---: |
| clojure.core | 226 | 118 | 7 | 6,921 | 9,800 |
| clojure.string | 12 | 2 | 0 | 217 | 297 |
| clojure.set | 3 | 0 | 0 | 72 | 72 |
| clojure.edn | 0 | 1 | 0 | 0 | 297 |
| Total | 241 | 121 | 7 | 7,210 | 10,466 |

Of the 121 errors, 90 reported an unbound name. Some are dependencies
of the test. For example, adding `assert` unlocked all 31 assertions
for `lazy-seq`. The seven count differences were `boolean?`, `byte`,
`double`, `int`, `juxt`, `long` and `merge`. There were no timeouts,
skips or forced T2 fallbacks.

Comparing these rows with the ClojureNative column from `3e68e86f8`
gives 177 passes in common, 64 for Evergreen alone, 80 for
ClojureNative alone and 48 for neither. ClojureNative was last run
in that paired comparison. The two sets exercise different subsets
of the suite, so matching the total of 257 would still leave gaps.

To reproduce this sweep, use the Evergreen commands above with
`--jobs 5`. The egclj SHA-256 was
`cb09324300dfaad5960228ed963323c0c3315c7daa8c87a0d9cddbcfdefc8531`.

### Evergreen rerun at `4ed6280c0`

The [full sweep](results/4ed6280c0-evergreen.tsv) retained all 241
previous passes and added ten. All three modes agreed on every group.
The change allowing repeated parameter names unlocked the 13 assertions
in `reduced` as well as the anonymous functions used in `reduce-kv`.

| Upstream group | Passed | Execution errors | Count differences | Assertions in passing groups | JVM assertions |
| --- | ---: | ---: | ---: | ---: | ---: |
| clojure.core | 236 | 108 | 7 | 7,077 | 9,800 |
| clojure.string | 12 | 2 | 0 | 217 | 297 |
| clojure.set | 3 | 0 | 0 | 72 | 72 |
| clojure.edn | 0 | 1 | 0 | 0 | 297 |
| Total | 251 | 111 | 7 | 7,366 | 10,466 |

Of the 111 errors, 81 reported an unbound name. The same seven groups
still differed in assertion counts. Comparing with the previous
[ClojureNative results](results/3e68e86f8-suite.tsv) gives 187 passes
in common, 64 for Evergreen alone, 70 for ClojureNative alone and 48
for neither. ClojureNative was not rerun for this table.

Use the same Evergreen command with `--all --jobs 5`. The executable
SHA-256 was `336a9905b32b731de9ee3619f8fd66b9e3e406cc537b1439fe64395facbdb1f3`.

### Paired rerun at `cb2768e8f`

The [paired sweep](results/cb2768e8f-suite.tsv) gives both implementations
257 complete groups. They agree on 192 passes. Each implementation passes
65 groups the other misses. The sizes of those groups differ, with 7,578
of 10,466 assertions in complete groups for Evergreen and 6,056 for
ClojureNative. Partial results earn no credit in either total.

| Outcome | Both | Evergreen only | ClojureNative only | Neither |
| --- | ---: | ---: | ---: | ---: |
| Passed with matching JVM counts | 192 | 65 | 65 | 47 |

| Runtime | Passed | Execution errors | Failed checks or reported errors | Count differences | Skipped | Timed out |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Evergreen (each mode) | 257 | 104 | 0 | 8 | 0 | 0 |
| ClojureNative | 257 | 44 | 42 | 15 | 11 | 0 |

Evergreen kept all 251 previous passes and added `fnil`, `update-in`,
`random-sample`, `swap!`, `reset!` and `remove-watch`. All three modes
agreed on every group. ClojureNative retained every status from
`3e68e86f8`. Its `remove-watch` run stopped while expanding `dosync`.

Both hosts ran 74 of 93 `atom` assertions because 19 type checks use
the JVM reader feature. Neither loaded `add-watch`, where a reader
conditional omits the catch type on these hosts. In a separate Evergreen
diagnostic, selecting those clauses with `:egclj` and using the native
`Atom` class for `clojure.lang.Atom` passed 93 and 34 assertions
respectively. The table uses only unchanged test files.

Use the paired commands under `6fc160228` with the same ClojureNative
build and JVM Clojure 1.12.5. The egclj executable SHA-256 was
`91858a76c6b21ea6aaf56f3d71bde32c0663ef232d38c88115794d6c51952a79`.

## Sequence and partition coverage at `44f6eec9f`

The [paired comparison](results/44f6eec9f-suite.tsv) uses the same
369 groups and 10,466 JVM assertions. Evergreen retained every pass from
`cb2768e8f` and added 20, including `keep`, `mapcat`, `partition`,
`partition-all` and `transduce`. All three modes agreed on every group.
ClojureNative's results were unchanged.

| Outcome | Both | Evergreen only | ClojureNative only | Neither |
| --- | ---: | ---: | ---: | ---: |
| Passed with matching JVM counts | 206 | 71 | 51 | 41 |

| Runtime | Passed | Assertions in passing groups | Execution errors | Failed checks or reported errors | Count differences | Skipped |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Evergreen (each mode) | 277 | 8,092 | 84 | 0 | 8 | 0 |
| ClojureNative | 257 | 6,056 | 44 | 42 | 15 | 11 |

Neither host timed out. The separate [157 example programs](results/44f6eec9f-cases.jsonl)
exercise [94 public names and 148 signatures](results/44f6eec9f-evidence.tsv).
Both hosts matched 141 examples. Evergreen alone matched the other 16.
Those examples target implemented features and cannot estimate coverage
of the full library.

To repeat on Linux x86-64, check out `44f6eec9f`, build with
`make egclj` and use the same ClojureNative binary as above. Its
`print-binary-version` ends in `6dee92db4ee9fa58d435717db067818dd49d466770748b0994627254ac20c06a`.
Both result sets record the same egclj SHA-256,
`b9a10410fae98d0b5596c7ee102fafe0906de8d05d2e479701676aeabfb5f13c`.
The full suite reports a nonzero status for incomplete groups.

```sh
python3 tests/languages/clojure-coverage.py --cljn jank --out build/clojure
python3 tests/languages/clojure-suite.py --all --jobs 4 --cljn jank
python3 bench/clojure/suite_table.py build/clojure/suite.jsonl --out build/clojure/paired.tsv
```

## Strings, identifiers, numbers and hierarchies at `c7220e5fe`

The [full comparison](results/c7220e5fe-suite.tsv) retained all 277
previously passing groups and added 32. All three Evergreen modes agreed
on every group. ClojureNative's outcomes were unchanged. The denominator
is still 369 groups with 10,466 JVM assertions. Each group must pass
with the same test and assertion counts as Clojure 1.12.5.

| Outcome | Both | Evergreen only | ClojureNative only | Neither |
| --- | ---: | ---: | ---: | ---: |
| Passed with matching JVM counts | 233 | 76 | 24 | 36 |

| Runtime | Passed | Assertions in passing groups | Execution errors | Failed checks or reported errors | Count differences | Skipped |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Evergreen (each mode) | 309 | 8,751 | 49 | 0 | 11 | 0 |
| ClojureNative | 257 | 6,056 | 44 | 42 | 15 | 11 |

Neither host timed out. The [221 separate examples](results/c7220e5fe-cases.jsonl)
exercise [140 public names and 209 signatures](results/c7220e5fe-evidence.tsv).
Both hosts matched 187 programs. Evergreen alone matched 34. For example,
`(prn (subs "a😀b" 1 3))` printed the quoted emoji on the JVM and in all
Evergreen modes. ClojureNative wrote just the first two UTF-8 bytes
(`f0 9f`) inside the quotes. The harness records the invalid output as an
error and continues with the remaining examples.

To repeat, use the commands and ClojureNative binary above with Evergreen
`c7220e5fe`. Both comparisons used egclj SHA-256
`2ffc0b588b6003322c5bdedc943b49f9200ff861f2dd309848c51ece81af1cc2`
and suite revision `190712e94e1b5c8d26dc11229817a0e759b97831`.

## Multimethods, slices and namespace tests at `11cf1e7e8`

The [full comparison](results/11cf1e7e8-suite.tsv) retained all 309
previously passing groups and added 23. All three modes agreed on every
group. ClojureNative's outcomes were unchanged. The same 369 groups
contain 373 tests and 10,466 assertions on JVM Clojure 1.12.5.

| Outcome | Both | Evergreen only | ClojureNative only | Neither |
| --- | ---: | ---: | ---: | ---: |
| Passed with matching JVM counts | 249 | 83 | 8 | 29 |

| Runtime | Passed | Assertions in passing groups | Execution errors | Failed checks or reported errors | Count differences | Skipped |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Evergreen (each mode) | 332 | 9,216 | 24 | 1 | 12 | 0 |
| ClojureNative | 257 | 6,056 | 44 | 42 | 15 | 11 |

Neither host timed out. Test discovery now includes Vars with `:test`
metadata. This brings the `clojure.core-test.test` group to all four
tests and five assertions. The [256 example programs](results/11cf1e7e8-cases.jsonl)
exercise [169 public names and 243 signatures](results/11cf1e7e8-evidence.tsv).
Both hosts matched 215 examples. Evergreen alone matched 41.

The one Evergreen group with failing assertions is `parse-uuid`.
For example, JVM Clojure and Evergreen accept `"0-0-0-0-0"` as the
all-zero UUID. The suite's `:default` branch expects `nil`. An isolated
build selecting `:clj` passed all 18 assertions for this group. That
diagnostic contributes no passes to the table. Choosing `:clj` across
the suite also introduces JVM dependencies. At `4d9f83248`, replacing
the `egclj` reader feature with `clj` for the entire run added five groups
and lost 32 of 328 required passes, including tests that use Java numeric
constants through `number_range.cljc`.

To repeat the main comparison, use the commands and ClojureNative binary
above with Evergreen `11cf1e7e8`. Both comparisons used egclj SHA-256
`37e5d3d937efbae378bd4b2aca544bc5316781c0a3ab9fbc102106a136f20fbb`
and suite revision `190712e94e1b5c8d26dc11229817a0e759b97831`.

## File I/O, formatting and parallel calls at `202ee151e`

The [369-group sweep](results/202ee151e-suite.tsv) retained all 332
previous Evergreen passes and added nine. All three Evergreen modes
agreed on every group. ClojureNative's outcomes were unchanged.

| Outcome | Both | Evergreen only | ClojureNative only | Neither |
| --- | ---: | ---: | ---: | ---: |
| Passed with matching JVM counts | 253 | 88 | 4 | 24 |
| Matched output on 293 example programs | 225 | 68 | 0 | 0 |

| Runtime | Passed | Assertions in passing groups | Execution errors | Failed checks or reported errors | Count differences | Skipped |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Evergreen (each mode) | 341 | 9,356 | 15 | 1 | 12 | 0 |
| ClojureNative | 257 | 6,056 | 44 | 42 | 15 | 11 |

The four ClojureNative-only groups are `abs`, `destructure`, `repeat` and
`taps`. For `slurp` and `spit`, the upstream ClojureNative temporary-file
helper throws before the file operations run. The Evergreen adapter
creates real files in the test directory. A separate append example
produces `[nil "雪!"]` on both hosts. Each example runs in an isolated
working directory. ClojureNative had 48 errors and 20 output mismatches.
Neither comparison had timeouts.

The [example results](results/202ee151e-cases.jsonl) exercise
[193 public names and 269 signatures](results/202ee151e-evidence.tsv).
Two diagnostics have the local installation path replaced by
`<jank-prefix>`. Use the paired commands above at `202ee151e` with
the same ClojureNative build and JVM 1.12.5. Both runs used egclj SHA-256
`4caea9564554d2edc22a987f53d8e96f5cb6c9b7ab5ac05c06f6aa5b50e35e46`.
The group sweep began at `9fce9217e`. The next commit only corrected the
`line-seq` signature in the example manifest.

## Reader, binding and concurrency coverage at `fa6aa6423`

Evergreen passed **345 of 369 groups** (93.5%) on all three tiers in
the [pinned suite](results/fa6aa6423-suite.tsv). ClojureNative passed
257 (69.6%). Both retained every previous pass. Evergreen added
`destructure`, `ex-message`, `taps` and `with-precision`. These percentages
describe this suite. It covers only part of the standard library.

| Outcome | Both | Evergreen only | ClojureNative only | Neither |
| --- | ---: | ---: | ---: | ---: |
| Passed with matching JVM counts | 255 | 90 | 2 | 22 |
| Matched output on 332 example programs | 239 | 93 | 0 | 0 |

| Runtime | Passed | Assertions in passing groups | Execution errors | Failed checks or reported errors | Count differences | Skipped |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Evergreen (each mode) | 345 | 9,469 | 8 | 2 | 14 | 0 |
| ClojureNative | 257 | 6,056 | 44 | 42 | 15 | 11 |

The ClojureNative-only groups were `abs` and `repeat`. On Evergreen,
the default branches attempt checked multiplication of the minimum long
by −1 and use booleans as repetition counts. JVM Clojure chooses
different branches in both files. The two Evergreen assertion failures
at group level were `parse-uuid` and `clojure.edn-test.read-string`.

The [example results](results/fa6aa6423-cases.jsonl) include all 293
previous programs with unchanged expected output and outcomes. The
[evidence index](results/fa6aa6423-evidence.tsv) now covers examples for
215 public names and 301 declared arities. ClojureNative reported 70
errors and 23 output differences. Five stream examples failed during
macro expansion before reaching `read`. Neither run had timeouts.
Three diagnostics replace the local install path with `<jank-prefix>`.

Use the paired commands above at `fa6aa6423`, JVM Clojure 1.12.5 and
the same ClojureNative build (`6dee92db`). Both comparisons used egclj
SHA-256 `ce7b4e02a0dfd2bb7a9d5068c2d16d1650aa685f17d79beec980764cb0298ac6`.

### Separate reader diagnostic at `2a3c4c43e`

After the Integer and reader changes, the normal binary passed 17 of
the remaining 24 groups (685 of 997 reference assertions in passing
groups) when reading each test file with the additional `:clj` feature.
Run `python3 tests/languages/clojure-suite.py --clj-branches` to repeat
this [diagnostic](../../tests/languages/README.md#native-clojure).
It uses `read` and `eval` on the pinned source. The results above exclude
this run. The seven remaining groups here were `atom`, `boolean-qmark`,
`empty`, `eq`, `not-eq`, `num` and `proxy`.

One JVM baseline run failed the agent watch check at
`add_watch.cljc` line 334, which also failed once during an Evergreen
trial. In a smaller JVM example a watch installed just after `await`
observed the unchanged value once in 180 trials. The runner rejected
the failed baseline. The next run passed the full reference check.

## First whole-script measurements

[Raw samples](results/689480452-scripts.jsonl) use Evergreen `689480452`
in automatic mode and the December 29 jank 0.1 alpha Ubuntu Noble amd64
package on a shared Fedora 44 machine with an Intel Core Ultra 7 255H.
Package SHA-256 is
`ab614020ae577f5c156cb860e5499c49f80751d50ab49c9590b71b9c2c242d7f`.
The first JSON record pins both executables and the workload digest.
For this unpacked Ubuntu package on Fedora, the precompiled header was
built with the redundant explicit `/usr/include` search path removed
from the bundled Clang invocation so GCC 16 headers were searched first.
The header was already cached at the start of every timed run.

Each script first passed a JVM check. Each native runtime then ran an
untimed correctness check. Only successful combinations entered ten
randomly interleaved rounds with seed 291. Each timing spans process
launch through exit, including compilation and output. Any wrong answer,
diagnostic, timeout or nonzero exit disqualifies that comparison and
makes the benchmark command exit nonzero after writing the report.

Times are medians in milliseconds ± median absolute deviation. Ratios
divide ClojureNative time by Evergreen time. The 95% intervals resample
paired rounds 5,000 times with seed 42. These results describe one
shared-machine session. They include startup and say little about
long-running programs. Repeat on a quiet host before drawing conclusions.

| Script | Evergreen | ClojureNative | Ratio [95% interval] |
| --- | ---: | ---: | ---: |
| Minimal script | 334.2 ± 7.8 | 824.9 ± 8.2 | 2.47 [2.42, 2.56] |
| Fibonacci | 682.5 ± 7.1 | 2474.5 ± 27.5 | 3.63 [3.58, 3.69] |
| Sum | 607.9 ± 5.7 | Wrong result | — |
| Higher-order calls | 665.8 ± 7.4 | 3137.4 ± 27.3 | 4.71 [4.61, 4.80] |
| Vector | 911.7 ± 9.2 | Wrong result | — |
| Map | 821.4 ± 5.8 | Wrong result | — |
| Lazy sequence | 385.4 ± 6.4 | 837.2 ± 19.1 | 2.17 [2.10, 2.26] |
| Strings | 432.0 ± 6.1 | 2129.6 ± 79.7 | 4.93 [4.74, 5.21] |
| Grouping | 457.6 ± 3.7 | 940.1 ± 24.6 | 2.05 [1.99, 2.11] |
| Macro | 337.8 ± 7.9 | 946.2 ± 16.3 | 2.80 [2.69, 2.88] |
| Integer boundary | 333.4 ± 6.0 | Wrong result | — |

The geometric mean ratio was 3.19 across the six shared, correct workloads,
excluding the minimal script. The three sums and the integer boundary
case all produced results consistent with signed 32-bit wraparound on
this build of ClojureNative. For example, `(+ 2147483647 1)` produced
`-2147483648` instead of `2147483648`. No timings from those four cases
contribute to the ratio.
