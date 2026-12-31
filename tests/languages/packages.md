# Independent package survey

[packages.json](packages.json) freezes 18 additional test-bearing
distributions before porting, including the declared test entry points,
installer, archive URL and SHA-256 of the downloaded bytes. The selection
uses the [Snow Fort index](https://snow-fort.org/s/repo.scm) with SHA-256
`1d3b88e3890c92e9e486f611cc8d557b62f7832752e896b758453c7aaafccd4c`.
Akku also installs Snow packages from pinned archives. These are separate
packages, with several from the same maintainers. The pre-existing
string-inflection, tap and number-util suites do not count toward the
new selection.

## Before porting at 345235b26

| Installer | Packages | Dependency or obstacle identified by inspection |
| --- | --- | --- |
| Akku | retropikzel vector2, vector3, assert, memoize, vector-keys | Portable base and TAP with SRFI 64 |
| Akku | retropikzel alist-util, iteration-util | Also need SRFI 1 |
| Akku | retropikzel string-util | Also needs read-util |
| Akku | retropikzel write-util, read-util | Fixed /tmp/mouthtestfile path and shared test body. Isolate the path and avoid double counting. The read test also imports shell-util. |
| Snow | nytpu getopt, contracts | Chibi launcher lines, SRFI 1 and 64. Contracts uses a relative include. |
| Snow | rapid test, box | Test-only libraries and a separate test runner |
| Snow | lassik shell-quote, dockerfile | Need Chibi match and output comparison. Dockerfile also needs unpack-assoc. |
| Snow | fisherro pipe | Needs Chibi test |
| Snow | chibi voting | Needs Chibi test, SRFI 227, Scheme vectors, hash tables and sorting |

The voting package calls for SRFI 125 and SRFI 132 through the standard
library names. SRFI 125 in turn requires SRFI 128 comparators. These
imports, plus the Red Edition suites, provide independent test cases
for library work. A package is credited only after running its tests
from a clean installation and checking the output.

## Results on egscm at af6f2204c

Run `make test-scheme-packages` with Chibi and Akku as described in
[the test guide](README.md). The 11 additional passing suites account for
156 passes and two expected failures. All counts are checked individually.
The four TAP skips in the original selection are unchanged.

| Installer | Package | Pass | Expected failures | Notes |
| --- | --- | ---: | ---: | --- |
| Snow | nytpu-getopt | 55 | 0 | Original Unix launcher line |
| Snow | nytpu-contracts | 25 | 0 | Tests include the installed body by relative path |
| Snow | rapid-test | 51 | 2 | Test runner checks its own failure handling |
| Snow | rapid-box | 3 | 0 | Uses the installed Rapid runner |
| Akku | alist-util | 8 | 0 | |
| Akku | memoize | 5 | 0 | |
| Akku | vector-keys | 3 | 0 | |
| Akku | assert | 2 | 0 | |
| Akku | write-util | 2 | 0 | Redirect four references to a shared scratch file into the temporary directory |
| Akku | vector2 | 1 | 0 | |
| Akku | vector3 | 1 | 0 | |

Seven remain outside the passing count. Iteration-util exports an
undefined `range`. String-util uses an invalid string escape and requires
a fixture. Read-util is installed as a dependency but its overlapping
test requires shell-util. The two Lassik packages, pipe and voting still
need the dependencies listed above.

Snow runs Chibi from the installer's current directory. For contracts
the runner stages the verified include there, checks that Snow installed
the same bytes, then points Evergreen at the installed file. Both Rapid
packages ship separate test libraries which the runner stages from
their verified archives. Snow's automatic yes option can continue after
a failed test, so CI also requires the Chibi success message.
