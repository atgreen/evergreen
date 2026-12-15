# Direct x86-64 character stores

Four cached Babel loads of a frame-pointer build of 0b081a498 put
1,050 exclusive user-cycle samples in Objects::write. The closest
managed callers included %REPLACE (232), an anonymous function (169),
MATERIALIZE-LITERAL (93), %COPY-NAME (79), DECODE-METADATA (57) and
%GET-OUTPUT-STREAM-STRING (56). Several copy characters. Neither a
character nor the destination lane contains a reference.

The [paired data](babel-character-store-pairs.csv) compare ordinary
Linux x86-64 release builds on an Intel Core Ultra 7 255H, CPUs 6–7.
Each of 25 rounds shuffled the baseline, direct character stores and
a third experimental build using a 32-entry fresh-vector address cache
with Python Random(2026). The CSV retains the first two variants by
name, in execution order. Each had a separate warmed HOME. Every
babel.trial started a process, waited for readiness, timed LOAD-SYSTEM,
then verified UTF-8. All 51 FASLs kept their sizes and modification times.

Run `python3 bench/fasl/loader_report.py bench/fasl/babel-character-store-pairs.csv`.
Median load fell from 793.859 to 752.442 ms. The paired median ratio
was 0.9504 with a bootstrap 95% interval of [0.9182, 0.9676]. This was
a busy host. Compare within rounds only. Adding the vector cache to
the character change gave 1.0004 [0.9784, 1.0260], so we left it out.

In four separate cached loads per ordinary release build, perf sampled
user cycles every 500,003 events on cpu_atom between the request and
response. Objects::write accounted for 869 of 9,482 main-thread samples
before and 437 of 9,078 after. These are exclusive samples. Reference
stores still need the existing generational barrier.
