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
