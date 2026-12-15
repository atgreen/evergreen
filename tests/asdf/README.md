# ASDF 3.3.7 compatibility

Use the supplied `lisp/asdf.lisp` with its EGCL-specific UIOP branches.
The tested file has SHA-256
`25fbd5dc78e90e66b2f0ed3f557d6a8d0d7a7b6518de2af7ab5eed4ef17b7ee1`.
Keep the input unchanged as the compiler grows.

Run the checks separately from the repository root.

| Command | What it establishes |
|---|---|
| `tests/asdf/run.sh method` | Compare dispatch on the first UIOP condition with SBCL using the native compiler. |
| `tests/asdf/run.sh lookup` | Compile through NOTE-PACKAGE-FISHINESS and exercise package lookup, interning and SYMBOL-CALL without a host Lisp. |
| `tests/asdf/run.sh definition` | Compare PACKAGE-DEFINITION-FORM during macro expansion and at run time against the same expected DEFPACKAGE. |
| `tests/asdf/run.sh reexport` | Compile through the early UIOP compatibility forms, then check package aliases and external symbol identities. |
| `tests/asdf/run.sh frob` | Verify FROB-SUBSTRINGS substitution, deletion, identity and callback behavior in native macros and file code. |
| `tests/asdf/run.sh lists` | Run UIOP list utilities in both phases and exercise NEST, IF-LET and WHILE-COLLECTING. The optional debug loader is uncalled. |
| `tests/asdf/run.sh characters` | Check the target character hierarchy and feature changes across reading, compilation and loading. |
| `tests/asdf/run.sh strings` | Exercise STRCAT and bounded SPLIT-STRING with narrow and wide characters at compile and load time. |
| `tests/asdf/run.sh timestamps` | Check fixnum ordering and sentinel values with UIOP's timestamp reducers in both phases. |
| `tests/asdf/run.sh hooks` | Check duplicate registration, immediate and deferred invocation, constant functions, partial application and ACCESS-AT. Exercise named hooks via FDEFINITION. Evaluated designators remain open. |
| `tests/asdf/run.sh unix` | Run UIOP’s directory splitting, file extension splitting and Unix namestring printing in both phases. |
| `tests/asdf/run.sh command` | Run UIOP RUN-PROGRAM and check the order of captured stdout, stderr and status on nonzero exit. |
| `tests/asdf/run.sh processors` | Run UIOP stream processors with EQL and string specializers and select a line by keyword. |
| `tests/asdf/run.sh process` | Instantiate UIOP PROCESS-INFO and check its stream accessors after a slot write. |
| `tests/asdf/run.sh quit` | Run UIOP QUIT with default stream flushing and verify cleanup output and process status. |
| `tests/asdf/run.sh syntax` | Exercise UIOP safe reading, terminal and synonym input, adjustable string output, null streams, flushing, buffered copying and linewise copying at macro expansion and execution. |
| `tests/asdf/run.sh stdio` | Check UIOP’s saved standard streams at expansion and load time, then refresh them under dynamic bindings. |
| `tests/asdf/run.sh rmdir` | Exercise UIOP DELETE-EMPTY-DIRECTORY during expansion and execution. Check Unicode, missing paths, nonempty directories, symbolic links and type errors in a private tree. |
| `tests/asdf/run.sh filesystem` | Compile through ENSURE-PATHNAME. Check OS-COND, WILDEN, PARSE-UNIX-NAMESTRING and native namestring conversion during expansion and execution. |
| `tests/asdf/run.sh paths` | Run UIOP MERGE-PATHNAMES* during expansion and execution. Check absolute and relative directories, HOME, hidden files, neutral defaults and dynamic binding restoration. |
| `tests/asdf/run.sh shortcut` | Check scoped octet input, EOF, position, list bounds, cleanup after THROW and multiple values. Parse valid, truncated and invalid .lnk files through UIOP during expansion and execution. |
| `tests/asdf/run.sh directory` | Run UIOP GETCWD and CHDIR during macro expansion and at runtime in a temporary tree. Check root, Unicode, missing directory conditions, cleanup and bounded Unix namestring parsing. |
| `tests/asdf/run.sh identity` | Check UIOP’s implementation, OS, architecture and version string across both phases. |
| `tests/asdf/run.sh environment` | Exercise UIOP GETENV, GETENVP and SETF with missing, empty and Unicode values in an isolated process. |
| `tests/asdf/run.sh os` | Check UIOP operating system detection, OS-COND expansion and nested feature tests during compilation and execution on Linux. |
| `tests/asdf/run.sh version` | Parse UIOP’s version, reject malformed input, increment and compare versions. VERSION= runs only at load time. |
| `tests/asdf/run.sh conditions` | Match warnings by type, package and format string and muffle them during expansion and execution. |
| `tests/asdf/run.sh classes` | Check COERCE-CLASS with keywords, class objects, superclass constraints and missing names. |
| `tests/asdf/run.sh source` | Start without ASDF and call CL:LOAD on the supplied source and check.lisp separately. Check cold and warm system loads with no host tools on PATH. |
| `tests/asdf/run.sh native` | Compile the unchanged supplied source followed by the driver as one file using EGCL without SBCL. Check cold compilation and warm FASL reuse in separate processes. |
| `python3 tests/asdf/repl.py` | After `compiler/bootstrap/build-asdf-repl.sh`, check the standalone REPL over a pipe and terminal and load the system twice. |
| `tests/asdf/run.sh reader` | EGCL's target reader recognizes the package declarations, SYMBOL-CALL and DEFINE-PACKAGE through the first use of that macro. Only DEFPACKAGE and IN-PACKAGE are executed. |
| `tests/asdf/run.sh sbcl` | A clean SBCL without preloaded ASDF loads the same source and exercises the fixture. This is the reference run. |
| `tests/asdf/run.sh egcl` | EGCL processes the file as a source provider before compiling the driver in T1. Use `TIER=allocated` for the general T2 compiler. This is an open milestone and failures propagate. |

Build the native image with `compiler/bootstrap/build-cold.sh` for
`source`, `native` and the UIOP prefix probes. Set `EGCL_IMAGE` to select another
image. The `reader`, `sbcl` and hosted `egcl` commands run independently.

The saved REPL links ASDF and its entry point into one native file unit.
The build runs ASDF initialization before saving the image. On startup,
EGCL runs the UIOP image hooks, resets pathname defaults to the launch
directory and evaluates input in the resident compiler session. ASDF
initializes its source registry on demand using the launch environment.
The REPL test covers discovery under `~/common-lisp/`, a user
`source-registry.conf` and an explicit `CL_SOURCE_REGISTRY` override.
The directory walker supports physical Unix paths with UTF-8 names.
You can also register a local system
explicitly, for example from the repository root

```lisp
(asdf:load-asd (truename "tests/asdf/egcl-asdf-probe.asd"))
(asdf:load-system "egcl-asdf-probe")
(uiop:symbol-call :egcl-asdf-probe :answer)
```

The test runs these forms in a temporary directory because the probe
writes `compiled.log`. This REPL uses the resident compiler's supported
top-level forms and a limited printer. It cannot yet execute every form
supported by the ordinary REPL, including interactive DEFSTRUCT. Runtime
errors outside the Lisp condition system can still terminate the process.

A successful prefix probe establishes only the behavior it exercises.
In particular, advancing through source forms during expansion does
not establish that the corresponding load actions have run. The hosted
provider requires EVAL while lowering LOAD-UIOP-DEBUG-UTILITY. The
standalone compiler has compiled the complete file and run its
initializers. The driver prints `EGCL-ASDF-LOADED` after checking
the version, feature and UIOP lookups. Only `EGCL-ASDF-PASS` on
both launches and an unchanged compilation log establish the system
load and cache result. To locate
a failure, run the combined source and driver with `--trace --cold-file`.
The first T1 entry runs the compiler. The second runs the load actions
and then the driver.

The source, native, sbcl and egcl commands each create a private tree and cache. The cold
process checks the version and advertised feature, exercises UIOP lookup,
loads the system definition and compiles a package and its consumer in
dependency order. The consumer uses the first file's macro. A call through
UIOP must return 42. A fresh warm process must obtain the same answer
without either compile-time log entry recurring.

The [reconciliation probe](ensure.lisp) runs the complete source through
ENSURE-PACKAGE. It creates and redefines a package in a compile-time macro
and again in native code, comparing both with SBCL. It checks nickname
replacement, documentation, removal of an inherited symbol, demotion of
an old export and export of an imported symbol.

The [parser probe](parser.lisp) includes the source up to the DEFINE-PACKAGE
macro. Compare both phase results with [SBCL output](parser.expected)
from printing MAIN's primary value with *PRINT-PRETTY* disabled. Repeated
and empty clauses exercise LOOP APPEND, COLLECT and independent accumulators.
The parser distinguishes omitted USE and RECYCLE from explicitly empty
lists.

The [reexport probe](reexport.lisp) continues through UIOP/PACKAGE* and
UIOP/COMMON-LISP. The original DEFINE-PACKAGE expansion runs at compile
time and in native load initializers. The probe checks the UIOP/CL nickname,
symbol identity and external status in each package.

The [substring probe](frob.lisp) continues through COMPATFMT. A macro
and a native call both run FROB-SUBSTRINGS with replacement, omission,
no match and a callback that writes twice through the local emitter.

The [upgrade probe](upgrade.lisp) continues through WITH-UPGRADABILITY.
The original macro installs definitions for both phases. CASE in the
helper checks target key identity, a single evaluation, empty clauses
and defaults. The prefix ends before LOAD-UIOP-DEBUG-UTILITY.

The [APPENDF probe](appendf.lisp) uses that same prefix and extracts the
original DEFINE-MODIFY-MACRO form from the later list utilities. It uses
the real WITH-UPGRADABILITY macro, skipping the intervening debug utility.
Compile-time and native calls check argument order, result identity, a
DEFSETF accessor and a symbol macro.

The [list utility probe](list-utils.lisp) adds the original list
manipulation and property-list sections to the upgrade prefix. It checks
proper and dotted lists, negative count rejection, ENSURE-LIST and
both removal functions using LOOP ON with CDDR.

The [character probe](characters.lisp) adds the original Characters
section to the upgrade prefix. Both expansion and native execution
classify Latin-1 and extended characters, check the two SUBTYPEP values
and observe UIOP's feature update. A compile-only feature affects later
reader conditionals without entering the runtime feature list. The
separate `strings` probe exercises STRCAT with computed string storage.

The [import probe](imports.lisp) includes the source through ENSURE-EXPORT
and closes its surrounding EVAL-WHEN. A compile-time macro and a native
call operate on separate destination packages. Both must retain the first
provider of a mixed symbol, record the shadowing import, remove its old
inheritance record, reject a conflicting import and select the first
home symbol during recycling. The ten results in each phase match SBCL.
The source also exercises CHECK-TYPE on packages, symbols, strings,
lists, hash tables and compound types.

The `asdf_package_lookup` regression links the complete source prefix
through NOTE-PACKAGE-FISHINESS in T1 and T2. It exercises the
missing-package report, generic dispatch, FIND-PACKAGE*, FIND-SYMBOL*,
INTERN* and SYMBOL-CALL. The mutation probe uses MAKE-SYMBOL*, IMPORT*,
EXPORT*, SHADOWING-IMPORT*, SHADOW* and UNINTERN* and compares the
resulting ownership, visibility and shadowing with SBCL.

A separate copy of the prefix includes the [reification probe](reify.lisp)
in the same compilation unit. A macro calls the UIOP helpers during
cross-compilation. Native code repeats the calls and both result lists
must match the SBCL reference. The probe checks context-relative package
names, keyword and standard symbol identity, and fresh uninterned copies.

The [fishiness probe](fishiness.lisp) calls RECORD-FISHY inside a
compile-time macro. Native execution starts with the original list
and runs NOTE-PACKAGE-FISHINESS both enabled and dynamically disabled.
This checks DEFVAR, PUSH and the two supplied macro expanders.

The [dummy symbol probe](dummy.lisp) includes the complete EVAL-WHEN
through RENAME-PACKAGE-AWAY. Both the macro and native code start with an empty
property list, create a fresh replacement and verify the reciprocal links
and the reason returned on a second lookup. NUKE-SYMBOL removes ordinary
imports from all packages and replaces shadowing entries with dummies.
The probe checks a package with a nickname appears once, then rehomes
an exported symbol and checks both explicit and default removal lists.
ENSURE-PACKAGE-UNUSED removes two users during iteration. Saved package
lists still identify both users and lookup stops inheriting the name
until the provider is added back.

The same unit exercises DELETE-PACKAGE* on separate compile-time and
native packages. Ordinary deletion leaves imported references in another
package. With `:nuke t`, UIOP removes both internal and external symbols
from the importer. Symbols borrowed from the importer survive both paths.
PACKAGES-FROM-NAMES maps names to packages, drops missing names and
keeps the first occurrence of each package even when a nickname comes
before its canonical name. FRESH-PACKAGE-NAME skips BUSY and its alias
BUSY-1. RENAME-PACKAGE-AWAY forwards keyword arguments through APPLY
and preserves the home and identity of an interned symbol. All sixteen
results must match a fresh SBCL FASL load.

The [definition probe](definition.lisp) includes the complete source
through PACKAGE-DEFINITION-FORM. It builds two packages that export
different symbols with the same name. A third uses one and takes a
shadowing import from the other. The macro and native calls must emit
the same DEFPACKAGE as SBCL, including sorted ordinary imports, exports
and internal names. The regression loads the printed native form in a
fresh world with only its dependencies and checks symbol identity,
visibility and shadowing. A missing package with :error NIL returns NIL.

The self-hosting milestone also requires a fresh EGCL image to perform
ordinary Lisp LOAD of this file and run the same system checks.

### Babel in the saved REPL

Use Evergreen's audited EGCL ports of trivial-features, Alexandria and
Babel. Keep this source registry separate from the default ocicl releases
so ASDF cannot pick another copy of the same system.

```sh
mkdir -p build/babel-ports
cp -f tests/asdf/ports/ocicl.csv build/babel-ports/
(cd build/babel-ports && OCICL_LOCAL_ONLY=1 ocicl install)
target/release/egcl
```

The checkout binary locates the ports relative to its executable, even
from another working directory. Explicit ASDF registries take priority.
An isolated registry with `:ignore-inherited-configuration` bypasses the
checkout fallback. A standalone copy outside target/release needs the
ports on its ASDF source registry.

Enter `(asdf:load-system :babel)` and then the remaining forms in
`tests/asdf/babel.lisp`. Check the output and errors in both a fresh
cache and a second process sharing that cache. The REPL recovers from
errors, so exit status alone cannot establish success.

After installing those ports and building the saved executable, run
`python3 tests/asdf/babel.py` from the repository root. The test starts
fresh processes with an isolated home and no tools on PATH. It
checks the initial package and platform features, runs the forms above,
and verifies that the warm process leaves the FASL cache unchanged.
It then loads Babel from cache and runs `(asdf:load-system :babel :force t)`
in the same process. The test checks that ASDF rewrites a Babel FASL,
preserves package and symbol identity, and still converts UTF-8 correctly.
