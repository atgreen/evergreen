# Recording events, embedding files and calling Java and Python

These examples use the Linux x86-64 ASDF REPL built by
`compiler/bootstrap/build-cold.sh --bundle`. Recording and embedding are
built in. The Java and Python systems are optional.

## Find where time went

For a single expression, use `(time (asdf:load-system :babel))`.
`TIME` evaluates the form once, writes a report to `*trace-output*` on
normal return and preserves all returned values. The three durations
are in microseconds. Elapsed time includes waiting. CPU time covers the
whole process, so other threads can push it above elapsed time. GC time
covers collection pauses on the current heap. Allocated bytes include
fresh Lisp objects and conses, excluding collector copies and native
buffers. For small operations, time a loop to reduce clock overhead.

For a breakdown by runtime event, start before the workload and stop before printing results. In the REPL,
each form itself requires compilation, so an empty experiment can include
code installation.

```lisp
(egcl-ext:events-reset)
(egcl-ext:events-start)
(asdf:load-system :egcl-python)
(py:call "math.sqrt" 9)
(egcl-ext:events-stop)
(egcl-ext:events-count)
(egcl-ext:events-summary)
(egcl-ext:events-report)
(egcl-ext:events-json)
```

The summary gives counts and summed durations. The report lists events in
completion order. Both use `*trace-output*`. Pass NIL to
`(egcl-ext:events-json nil)` for a string. JSON contains `dropped`, `deopts_at_return`
and `events`. The deoptimization total sums the exit counts of invocations
that returned on this thread while recording since the last reset. It
includes events evicted from the ring. Start recording before the invocation
and stop in a separate REPL form after it returns. Each event has a
completion time `ns` on a monotonic clock,
`duration_ns`, `kind` and `value`. Point events have zero duration.

| Kind | Value | Time measured |
|---|---|---|
| install | Native object bytes | Successful resident code installation, excluding Lisp compilation |
| gc-moved | Moved objects reported by the collector | Collection callback including root updates, excluding the outer stack walk |
| foreign | Argument count | One EGCL-FFI call into C, including a Java or Python bridge request |
| promotion | Candidate body index | Publication point |
| osr | Target body index | Successful loop entry |
| transition | Operation ID | Explicit recovery transition |
| deopts-at-return | Number of exits | Return to runtime, aggregated across that invocation |

A Java expression can involve several JNI requests, including boxing and
output drains. Counts describe the boundary, not the number of Lisp forms.
The log is local to the calling native thread and keeps the newest 4,096
events. Stop preserves the log. Reset clears it and restarts its clock,
preserving the recording state. No events are saved in the image.

## Carry a file in an executable

Use an absolute virtual name and a source file accessible during the build.
Omitting the second argument reads the file at the virtual name itself.

```lisp
(egcl-ext:embed-file "/app/greeting.txt" "greeting.txt")
(egcl-ext:embedded-files)
(egcl-ext:embedded-file-p "/app/greeting.txt")
(with-open-file (in "/app/greeting.txt")
  (read-line in))
```

Call `embed-file` before `egcl-ext:save-lisp-and-die`. An ordinary Lisp
build file loaded by ASDF can make the call. The original Evergreen
`:embedded-file` and `:embedded-tree` component classes are unavailable.

The saved image holds an octet vector and source modification time for
each exact path. Lisp OPEN checks these entries before disk. PROBE-FILE,
TRUENAME and FILE-WRITE-DATE recognize them. Each open stream has an
independent, read-only copy and cursor. UTF-8 and binary input use the
same stream operations as disk files. Directory enumeration, foreign code
and child processes see only the host filesystem. This mechanism does
not hide data from someone who can read the executable.

## Optional in-process bridges

Both bridges load their guest into the Lisp process through EGCL-FFI.
From the checkout root, set JAVA_HOME to a JDK with JNI headers. Python
needs a CPython 3.9 or later built with a shared libpython. Tested with
OpenJDK 25 and CPython 3.14 on glibc Linux.

```sh
export JAVA_HOME=/usr/lib/jvm/java-openjdk
make -C lib/egcl-jvm        # required for Java
make -C lib/egcl-python     # optional for Python, needs only a C compiler
export XDG_CACHE_HOME="$PWD/build/bridge-cache"
mkdir -p "$XDG_CACHE_HOME"
export CL_SOURCE_REGISTRY="(:source-registry (:tree \"$PWD/lib/\") :ignore-inherited-configuration)"
./target/release/egcl
```

Each Lisp call packs its arguments into a reusable nonmoving buffer and
makes one foreign call. The guest writes its reply into the same buffer.
Strings travel as UTF-8 and may contain NUL. Calls are synchronous, run
in the same process and have its full permissions.

EGCL-JVM loads `build/libegcl_jvm.so` from its system directory, or the
library named by EGCL_JVM_LIBRARY. Java's System.out and System.err
output returns with each call and goes to `*standard-output*` and
`*error-output*`.

PY runs `python3`, or the interpreter named by EGCL_PYTHON, once to find
its shared libpython and its `sys.path`, so a virtual environment's
packages are importable. EGCL_PYTHON_LIBRARY names the library directly
and skips that step. The optional shim built by `make -C lib/egcl-python`
saves a few foreign calls per request. Without it, PY makes them itself.
EGCL_PYTHON_SHIM names another shim.

### Python

```lisp
(asdf:load-system :egcl-python)
(py:call "math.sqrt" 9)                    ; 3.0d0
(py:exec "p = type('Point', (), {})()")
(let ((p (py:resolve "__main__.p")))
  (unwind-protect
       (progn (setf (py:getattr p "x") 10)
              (py:getattr p "x"))
    (py:release p)))
(handler-case (py:call "math.sqrt" -1)
  (py:exception (e) (py:exception-kind e))) ; "ValueError"
```

PY also supports IMPORT, CALL-METHOD, TYPEP, OBJECTP and STR. In CALL and
CALL-METHOD, a keyword and the value after it become a Python keyword
argument, with dashes as underscores: `(py:call "builtins.sorted" xs
:reverse t)`. NIL goes to None. False and None both return NIL. Integers
of any size, finite floats, strings and `bytes` return by value. Octet
vectors go to `bytes`. Explicitly release other Python objects. CPython
stays initialized for the process lifetime.

### Java

```lisp
(asdf:load-system :egcl-jvm)
(defparameter *vm* (java:start-jvm :options '("-Xmx128m")))
(java:static "java.lang.Math" "max" 21 42)
(egcl-jvm:call-static "java.lang.Integer" "parseInt" "(Ljava/lang/String;)I" "42")
(java:with-scope ()
  (let ((s (java:new "java.lang.StringBuilder")))
    (java:call s "append" "λ😀")
    (java:call s "toString")))
(java:stop-jvm *vm*)
```

JAVA selects overloads. EGCL-JVM accepts explicit descriptors. Use
JAVA:WITH-SCOPE or release references explicitly before shutdown. Use
JAVA:+NULL+ for Java null. A stopped JVM cannot restart in the same process.

The JNI implementation, Java reflection helpers and much of the Lisp API
come from Evergreen's lib/egcl-jvm at c0926876. The Python implementation
adapts its PY calling convention. Neither bridge currently exports Lisp
callbacks or automatically releases abandoned proxies. Never save live
guest objects or sessions in an image. Their IDs belong to one process.

## Check the examples

After building the REPL and both bridge libraries, with JAVA_HOME set,
run `python3 tests/asdf/bridges.py` for cold and cached systems, Python
without its shim and event validation. Run `python3 tests/selfhost/embedded.py` to build a separate
executable, delete its inputs and check its binary and character reads.

## Inspect a running definition

```lisp
(defun sq (x) (* x x))
(sq 3)
(sq 4)
(egcl-ext:explain-optimization 'sq)
(egcl-ext:function-invoke-count #'sq)  ; 2
(egcl-ext:function-tier 'sq)           ; 1
```

EXPLAIN-OPTIMIZATION returns a plist with :TIER, :INVOCATIONS,
:CODE-BYTES, :REASON and :ARITY, which is (REQUIRED . MAXIMUM) with a
NIL maximum for &REST or &KEY. :RESIDENT-BASELINE means the current
entry is T1 in the helper arena. The ordinary Linux x86-64 REPL
automatically promotes hot named REPL and FASL definitions between
inputs. A profiled bundle requires an explicit promotion mode.
:BASELINE-INSTALLED means the primary
entry still points to T1. :OPTIMIZED means the active entry points to T2.
The query reports current publication state, not the history of individual
optimization passes. :ENTRY-COUNTER-DISABLED indicates a build without
entry instrumentation. Unknown names and untracked closures have no
counts. T1 counters saturate at 2^32−1 and measure heat since the last
drain. T2 calls do not increase T1 heat. A saved function object retains
its own counter after a redefinition.

Closures created by the same nested lambda share its code, T1 entry
count and tier. The captured variables remain private to each instance.
For example, after evaluating these forms in a fresh REPL, both queries
refer to the same two T1 calls.

```lisp
(defun make-adder (n) (lambda (x) (+ x n)))
(defparameter *a* (make-adder 10))
(defparameter *b* (make-adder 20))
(list (funcall *a* 1) (funcall *b* 1))       ; (11 21)
(egcl-ext:function-invoke-count *a*)          ; 2
(egcl-ext:explain-optimization *b*)
```

REPL and FASL DEFUN bodies give each lifted function a zero-based
ordinal in installation order. Look for labels such as
`T2:COMMON-LISP-USER::MAKE-ADDER/LOCAL-0` in perf maps and jitdump.
A new definition may reuse the label. Existing closures keep their
old code identity, counters and relocation pools. Temporary evaluation
forms outside named definitions do not gain retained Core or worker
eligibility through this mechanism.

When perf output is enabled, methods loaded from FASLs also label
their nested functions in installation order. For example,
`T2:COMMON-LISP-USER::DESCRIBE-ITEM/METHOD-PRIMARY/INTEGER/LOCAL-0`
identifies the first lifted function in the primary method on INTEGER.
The labels are diagnostic only. They leave reflection and promotion
eligibility unchanged.

For a generic function G, use these calls to inspect first-argument
dispatches and the first four receiver classes observed.

```lisp
(egcl-ext:generic-receiver-profile 'g)
(egcl-ext:generic-receiver-profile-count 'g)
(egcl-ext:generic-receiver-profile-distinct-count 'g)
```

Each row contains a class name and hit count. The total includes other
classes. The first dispatch after method replacement starts fresh.
The generated live dispatcher holds its profile in its traced literal
pool. Diagnostics find that same vector in a private EQUAL table keyed
by function name, separate from user symbol properties. Reader and
SETF writer counts are independent. Saved generic functions and new
definitions with the same name share the diagnostic vector. Switching
between their method lists resets the counters and clears old receiver
classes. These observations alone do not authorize speculative inlining.

For a generated writer with a single standard primary accepting any
new value, the dispatcher can cache the exact class and instance slot
offset. Shared slots and obsolete layouts are excluded. On x86-64, T2
can probe this cache at a two-argument SETF entry for fixnum values.
It checks the current method list, signature, class, layout and slot
bounds before updating either counter or changing the slot. The
collector still sees the old slot value through the deletion barrier.
On a miss the ordinary dispatcher sees both original arguments.

For one required argument, the dispatcher can reuse the ordered
applicable methods for up to eight class precedence lists. Each entry
belongs to a specific method list. An EQL specializer anywhere in that
list rules out reuse, even when it did not match the first call. A hit
still validates the current optional and keyword arguments and builds
fresh next-method continuations. Replacement arguments trigger a fresh
applicability check. The history holds class names and method rows,
without retaining the arguments or publishing callable targets to T2.

`(egcl-ext:generic-method-profile 'g)` reports up to two validated
direct primary targets. For example, `((POINT 2 0 1 37))` says the
POINT receiver in bin 0 has 37 observations and selects method 1 in
generation 2. Bins and method positions are zero-based. The numeric
triple (generation, bin, position) is local to the named profile in
this image. Switching method lists advances the generation. A query
also compares the live definition and class binding, so replacing a
method hides stale rows even before the next dispatch.

Counts measure receiver observations, including failed calls. A row
requires a validated direct cache line. Secondary dispatch, method
chains and auxiliary methods are excluded. The diagnostic adds no
method or instance references. A compiler can copy the numeric triple
as a hint. It must revalidate it on the mutator and guard the binding,
method list, receiver layout and call shape before using a target.

On x86-64 the background compiler can inline one direct primary
inside the generic dispatcher. The usual receiver and method-list
checks still run. The receiver must account for at least 95% of at
least 256 observations. At the indirect call, at least 16 samples
must agree on the same callable and cover at least 95% of samples.
This uses the receiver counts already available at promotion time.
The worker receives a numeric code identity and the small Core body.
The generated code checks the identity of the selected callable on
each execution. The generic entry retains its normal argument checks.

Eligible bodies return an argument or a fixnum constant, or add or
subtract a fixnum constant from the second user argument. A type miss,
overflow or target change calls the already selected function with
the original arguments. The hit has no calls, polls or observable
effects before the last guard, so a miss needs no reconstructed frame.
The inline expansion has a 128-byte limit. More complex methods keep
the ordinary call.

The compiler retains Core for live generic entries, so the background
worker can promote a dispatcher without freezing its method list. For
one primary with exactly one or two required arguments supplied, the
dispatcher calls the method with an empty next-method continuation.
After 32 observations of the first receiver class, a successful match
can cache a primary directly. This requires a standard instance,
a class specializer (including T) and an unrestricted second argument
if present. The second observed class can cache its own function
after a successful check at 32 observations. If the first class
never qualifies, the dispatcher keeps using normal selection.

For example, two sibling classes can each define a different primary.
The dispatcher checks that exactly one method applies to this receiver
and that every competing method is also a primary whose applicability
depends only on the receiver class. An EQL specializer anywhere in
the method list rules this out, even if it missed on the training call.

When two required arguments are specialized, a hot first class can
instead select a closure that checks the exact class of the second
instance. Both arguments must be instances on the training call. All
competing methods must be primaries with class specializers. A closure
checks two second-argument classes directly. A third eligible class creates
a traced vector with room for 14 more class and method pairs. Each
addition publishes a fresh snapshot. A full vector keeps its entries
until the outer method-list guard fails. Only a single applicable
primary can enter the cache. Other calls repeat applicability checks
and preserve any chain of next methods. The outer dispatcher records
each call once, including a second-class miss. Only the outer dispatcher
promotes independently.

Each hit checks method-list identity and the exact class object, updates
both counts and forwards all return values. A miss uses ordinary dispatch
with the original arguments. Changing the method list clears both keys
on the next observation. This relies on the current class installer
preserving precedence for a given class identity. Extra arguments,
auxiliary methods and multiple applicable primaries use general method
combination.

Generated DEFCLASS readers carry their slot name through a dedicated
FASL action. Each validated class can cache its own instance field
offset. A hit reads the current value from the receiver. Shared slots
and unbound values use the original method, preserving SLOT-UNBOUND.
A single generated reader can remember 14 further exact class and
offset pairs beyond the two direct keys. This history is built only
on successful instance-slot lookups. Diagnostic counts still cover
the first four classes and the total includes every class. The next
observation after method replacement clears the history and both
direct offsets.

## Sample Lisp call stacks

EGCL-PROFILE is a statistical profiler built into the REPL. It needs no
external tool, and it reports Lisp names, tiers and call paths.

```lisp
(defun hot (n) (let ((s 0)) (dotimes (i n s) (setf s (logand (+ s i) #xffff)))))
(defun driver () (loop repeat 50 sum (hot 1000000)))
(egcl-profile:with-profiling (:interval 0.002 :report :flat)
  (driver))
(egcl-profile:report egcl-profile:*profile* :type :graph)
(egcl-profile:callers egcl-profile:*profile* 'hot)  ; (("COMMON-LISP-USER::DRIVER" . 41))
(egcl-profile:save-profile egcl-profile:*profile* "run.prof")
(egcl-profile:write-speedscope egcl-profile:*profile* "run.speedscope.json")
```

WITH-PROFILING returns the values of its body and sets `*PROFILE*`.
START-PROFILING and STOP-PROFILING do the same in two steps. STOP-PROFILING
returns the profile. Only one recording runs at a time. The options are:

| Option | Default | Meaning |
|---|---|---|
| `:interval` | 0.01 | Seconds between samples, at least 100 µs |
| `:max-samples` | 100000 | Samples kept. Later samples count as dropped |
| `:max-depth` | 128 | Frames kept per sample, innermost first, at most 512 |
| `:threads` | all | A thread or list of threads to sample |
| `:observe` | T | Note the function running when each sample was asked for |

A sampler thread wakes every interval. It asks each thread that is running
Lisp for a sample at its next poll, as INTERRUPT-THREAD does. Threads that
are parked, waiting, sleeping or in a blocking POSIX call are not sampled.
The program runs with two threads while the profile records. The thread
walks its own frames at the poll and records them in tables the runtime
reserved at the start. Taking a sample allocates nothing. A full table
drops the sample and the report shows the count. Frames are interned by
definition, revision, tier and name. A profile holds only these strings
and numbers. It does not keep code alive, and it stays valid when a
function is redefined.

A poll is not where the thread was when the sampler asked. A small
function without a poll of its own has returned before its caller's next
poll, so the poll charges the time to the caller. This is safepoint bias.
On Linux x86-64 the sampler also sends SIGPROF to each thread it asks. The
handler notes the interrupted PC. The sample keeps the function at that
PC, or marks it as runtime or foreign code. In FLAT and REPORT, the
corrected self count (`:attribution :corrected`, the default) charges the
noted function. The observed count (`:attribution :observed`) charges the
frame that answered at its poll. REPORT prints both. The call tree uses
only the polled frames. The handler uses SA_RESTART. A foreign call that
blocks in a system call that does not restart, such as `poll`, can see
EINTR. Pass `:observe nil` to send no signal.

Each sample also records its thread, its time and the tier (T1 or T2) of
its innermost frame. The T2% column of the flat report shows the share
of self samples that ran in T2 code.

| Function | Result |
|---|---|
| `flat` | Entries by decreasing self count: ENTRY-NAME, -SELF, -CORRECTED-SELF, -OBSERVED-SELF, -TOTAL, -T1, -T2 |
| `report` | Prints a `:flat` table or a `:graph` call tree |
| `call-tree`, `print-call-tree` | The tree as `(name count . children)`, merged by name |
| `callers`, `callees` | An alist of neighbouring functions to sample counts |
| `save-profile`, `load-profile` | A readable text file. A malformed file signals INVALID-PROFILE |
| `write-speedscope` | JSON for <https://www.speedscope.app>, one sampled profile per thread, unit weight per sample |
| `compare`, `print-comparison` | Change in each function's share of self samples between two profiles |

FLAT, REPORT, CALL-TREE, CALLERS, CALLEES and COMPARE accept `:thread`
with a thread ID from PROFILE-THREADS. The main thread is 0. SAMPLE-FRAMES
and SAMPLE-OBSERVED describe one sample. Run `tests/threads/run.sh` to
check the profiler with the other thread cases.

## Linux perf

Set EGCL_PERF_MAP=1 to create /tmp/perf-PID.map and
EGCL_PERF_JITDUMP=1 to create jit-PID.dump in the working directory.
Both also accept a fresh filename. Existing files are never overwritten.
Use a local executable filesystem so perf can see the jitdump marker.

```sh
EGCL_PERF_JITDUMP=1 EGCL_PERF_MAP=1 perf record -k 1 -e cpu-clock:u -- ./target/release/egcl < workload.lisp
perf inject --jit -i perf.data -o annotated.data
perf report --stdio -i annotated.data
```

Labels include the tier and Lisp name. A new definition gets a new
address range. Anonymous helpers without a published name are omitted.
Run `python3 tests/asdf/diagnostics.py` to compare all emitted records.

## Bundle ELF shared libraries

On x86-64 glibc Linux, embed trusted shared objects before saving an
application. The compiler reads the files into the image. The running
application loads them by SONAME, filename or explicit alias.

```lisp
(egcl-ffi:embed-foreign-library "libanswer.so" :names '("answer"))
(egcl-ffi:embed-foreign-library "libdependency.so")
(egcl-ffi:embedded-foreign-libraries)

;; In the saved application's entry function
(let* ((lib (egcl-ffi:load-foreign-library "answer"))
       (fn (egcl-ffi:foreign-symbol-pointer "answer" lib)))
  (egcl-ffi:foreign-call fn :int nil nil))
```

When building the libraries, assign each dependency a SONAME matching
its consumer's DT_NEEDED record. The loader resolves embedded dependencies
first. System dependencies like libc still come from the platform. Cycles
and collisions with an already loaded SONAME produce an error.

The native loader copies bytes into a sealed Linux memfd and uses
`dlopen` on its /proc/self/fd path. It retains descriptors for the
process lifetime. A fresh process must load the libraries again. No
extracted file, C compiler or original build directory is required.

Only load trusted code. Library constructors execute with process
permissions. Environment writes are disabled after native loading begins.
`FOREIGN-SYMBOL-POINTER` returns an ordinary foreign pointer, and
`FOREIGN-CALL` takes any scalar signature, as described in
[the foreign interface](ffi.md). The caller must supply the correct
signature. Embedded libraries stay loaded for the life of the process.

Run `python3 tests/ffi/embedded.py` for a two-library build, image save,
input removal and two independent launches.

## Compare memory use

~~~lisp
(room nil)                     ; allocation and last major GC
(room)                         ; also arenas, code, metadata and stacks
(room t)                       ; also walk old-generation object owners
(defparameter *before* (egcl-ext:memory-snapshot :histogram t))
;; Run the workload here.
(egcl-ext:memory-diff *before*)
~~~

A snapshot is a numeric property list. Pass two snapshots to
EGCL-EXT:MEMORY-DIFF for the second minus the first on shared keys.
The one-argument form takes a matching new snapshot. Reading statistics
allocates the result normally and never requests a collection.

* Allocated bytes count cumulative mutator allocation on this heap,
  excluding GC copies. Worker grants can include unused cells. Private
  object allocations appear when adopted. Live bytes are the last major
  sweep measurement, zero before the first sweep. Collections, major
  sweeps and cumulative pause microseconds accompany these numbers.
* Arena commitment counts the logical prefixes used in cons and variable
  object arenas, including free-list cells. Reservation covers those
  arenas at capacity including spare space. Separate boxed allocations
  are outside these counters. Neither counter measures resident pages.
* Code bytes sum body lengths including older versions. The JIT metadata
  estimate covers body and callable records, names, and primary metadata
  arrays. It excludes allocator overhead, nested buffers and compiler
  working storage. The first query accounts existing bodies. Subsequent
  queries in that entry account only appended bodies.
* Stack bytes are requested capacities for live native workers and
  scheduled fibers. They exclude guard pages and the host main stack.
* Histogram keys count old generation bytes by physical storage type.
  This avoids scanning private allocation buffers in use by workers.
  To compare retained objects, explicitly run a full GC before each
  snapshot. The histogram can include garbage between collections.

These measurements overlap and cannot be summed into process size.

## Process-wide flight recording

The standalone Unix CLI accepts EGCL_FLIGHT=1. This is separate from
the thread-local EVENTS-START API. The recorder merges events into one
timeline as they arrive. It records worker starts and exits, scheduling,
suspensions, waits, native calls and carrier pins, safepoint synchronization,
GC and code installation or tier changes. Durations of parks can include
time spent running other fibers on the carrier.

~~~lisp
(egcl-ext:flight-json nil)     ; return current history as a JSON string
(egcl-ext:flight-json t t)     ; print last triggered snapshot
(egcl-ext:watchdog-kick)       ; signal application progress
~~~

Times and durations use monotonic microseconds. Thread and fiber IDs
match thread dumps, with fiber zero for native execution. Only static
event kinds and scalar measurements enter the ring. A snapshot holds
up to 4,096 events. One more ring holds the most recent trigger. The
dropped count includes overwrites and events lost to producer contention.
A reader copies the history before encoding it.

| Environment variable | Behavior |
| --- | --- |
| EGCL_SLOW_MS | Freeze history when a completed event takes at least this long. |
| EGCL_WATCHDOG_MS | Freeze history and request a thread dump after this much time without a kick. Starts at process initialization. |
| EGCL_WATCHDOG_REPEAT=1 | Repeat dumps while overdue. Otherwise a kick rearms the watchdog. |
| EGCL_COOLDOWN_MS | Minimum time between triggers, shared by both sources. Default 10000. |

Either threshold enables recording. Use integer milliseconds from 1
through 86400000. A watchdog dump goes to original stderr. As with
SIGQUIT, a full output pipe may drop reports. Choose a deadline that
covers startup and intentional idle time. Have the application kick
from its progress loop. An independent timer kicking unconditionally
would hide a stall.

The design borrows the recent-history snapshot from
[Go FlightRecorder](https://go.dev/blog/flight-recorder), the bounded
recording model from [JFR](https://docs.oracle.com/en/java/javase/25/docs/api/jdk.jfr/jdk/jfr/Recording.html),
duration thresholds from [BEAM system monitoring](https://www.erlang.org/doc/apps/erts/erlang.html#system_monitor/2),
and the option of repeated timeout dumps from
[Python faulthandler](https://docs.python.org/3/library/faulthandler.html#faulthandler.dump_traceback_later).

## Read a live support report

On Linux or macOS, start a standalone process with EGCL_DIAGNOSTICS=1. Then use
the packaged Rust client as the same effective user. Source builds put
it in target/release/egclctl alongside egcl.

~~~sh
egclctl "$pid" threads
egclctl "$pid" memory
egclctl "$pid" counters --watch 1
egclctl "$pid" recording
egclctl "$pid" report --json
egclctl "$pid" --rates 1
~~~

Each connection selects one read-only operation. The server accepts a
protocol version and a single selector byte. There is no evaluator.
Threads shows redacted stacks. Memory shows process sizes and the last
available heap measurements taken during GC. Counters prints totals
or periodic rates with --watch. Recording returns a bounded JSON flight
snapshot (up to 1 MiB) if EGCL_FLIGHT=1 was enabled at startup.
The default report is JSON. Use --rates SECONDS to include sampled rates.

On Linux the socket is an abstract name, which disappears on process
exit. Both endpoints check [SO_PEERCRED](https://man7.org/linux/man-pages/man7/unix.7.html).
macOS has no abstract names, so the socket is a file named
egcl.UID.PID in the user's private temporary directory
(`getconf DARWIN_USER_TEMP_DIR`), removed at a normal exit and replaced
by a later process with the same PID. There both endpoints check
LOCAL_PEERCRED and the client checks LOCAL_PEERPID.
The client also checks the server PID. Processes sharing a UID share
this access. Do not opt in if those processes are untrusted.

The report includes scheduler queues, active threads and fibers, wait
reasons, open descriptor count, and cumulative execution starts, fiber
dispatches, collections and promotions. Rates are differences between
two samples divided by the interval. Each numeric stack frame is a
definition ID and tier. An empty array means the stack was unavailable.
The roster includes at most eight fiber examples. The JSON report limit is
64 KiB. Check the truncated and unavailable flags before interpreting a
partial report. A process with multiple windows reports the first active
team and process-wide counters.

An application can also call (egcl-ext:diagnostic-report) for JSON.
The process-wide event counters run only when live diagnostics or flight
recording is enabled at startup. Otherwise the report sets
`counters_enabled` to false and returns zeroes for these counters.
On-demand stacks, wait chains and heap snapshots remain available.
Passing a condition adds its type and relevant restart names. This
explicit Lisp call can run restart tests via COMPUTE-RESTARTS. Pass a
second argument with an already computed restart list or NIL to avoid
that step. Identifier lengths and character sets are restricted.
The remote client never runs Lisp, sees condition messages, binding
values, argument values or environment variables, or receives user
supplied thread or function names. There is no automatic upload.

### Collect evidence before a test times out

The Linux bootstrap and macOS CI jobs enable this for the thread and library
runners. To reproduce locally, use Bash 5.1 or newer and GNU timeout.

~~~sh
EGCL_CI_DIAGNOSTICS="$PWD/build/ci-diagnostics" tests/threads/run.sh
~~~

Each case gets a directory only if it reaches the collection window.
CI groups the dumps in the log and uploads the files for seven days.
A missing client or an unavailable snapshot leaves the test result intact.

The socket tests' harness (tests/sockets/harness.py) instead starts the
test with EGCL_SIGQUIT=1 and sends SIGQUIT before its timeout, then
prints the dump and saves it under EGCL_CI_DIAGNOSTICS. The macOS job
sets EGCL_CI_DIAGNOSTICS and uploads those files.

For other runners, start the test with EGCL_DIAGNOSTICS=1. Keep the PID of the actual
EGCL process. A runner can invoke this example 30 seconds before its
hard deadline with a fresh directory for each test. Keep the deadline
independent of the collector and retain the test's original exit status.

~~~sh
timeout 3 egclctl "$pid" threads >"$dir/threads-1.log" || :
timeout 4 egclctl "$pid" --rates 1 >"$dir/report.json" || :
timeout 3 egclctl "$pid" threads >"$dir/threads-2.log" || :
timeout 3 egclctl "$pid" memory >"$dir/memory.log" || :
~~~

The rates request samples a second of activity between the two dumps.
A repeated wait cycle with increasing wait times is evidence of a
possible deadlock. A quiet counter alone can also mean an idle worker.
Print the wait summary from the runner outside the test's captured
output, and save the files as CI artifacts. If the test started with
EGCL_FLIGHT=1, also capture `egclctl "$pid" recording` under a short
timeout while the process is alive.

### Inspect a long-running CI worker

The ASDF loop worker saves JSON reports after existing test phases.
Each worker attempt gets a separate directory. The harness captures the
live worker before shutdown or before killing it on a failed assertion.
If the worker has already exited, earlier samples remain available.
Only the manual workflow input `flight_recording` enables event history
for these tests. Reproduce that run from the repository root on Linux
with the following commands.

~~~sh
compiler/bootstrap/build-cold.sh --bundle --profile --preload tests/asdf/loop-worker.lisp
export EGCL_CI_DIAGNOSTICS="$PWD/build/ci-diagnostics"
EGCL_CI_FLIGHT=1 python3 tests/asdf/loop-worker.py
python3 tests/asdf/worker_diagnostics.py
~~~

The job summary flags probable wait cycles and three consecutive
increases in open descriptors, thread or fiber counts, or live bytes.
For live bytes it uses `live_at_last_major_bytes` only when
`major_collections` changes. The two fields appear after the first
major collection. Sampling never requests another collection.
Growth is advisory. The compiler may retain new definitions across
test phases, so compare equivalent phases before diagnosing a leak.

## Find a retaining path

Start a development image with EGCL_RETAINING_PATHS=1. Use a quiescent
window with no active workers. The inspector refuses parallel execution
and nested callbacks. It neither runs a GC nor installs a handle.

~~~lisp
(defparameter *cache* (vector (list (cons 4 5))))
(egcl-ext:retaining-path (car (svref *cache* 0)) :from '*cache*)
;; *CACHE* Strong path -> special[0] -> vector[0] -> car[0] ...
(egcl-ext:retaining-path (car (svref *cache* 0)) :limit 100000)
~~~

With FROM, traversal starts at the current value of that bound special.
This also works with a package or closure held in a special. Without
FROM, a breadth-first search starts at dynamic and global bindings,
property lists, installed closures, literal tables, helper caches and
external image roots. The report gives zero-based table or traced-field
indices. A closure edge follows only its environment. The search skips
the inspector's stack and transient argument and result packets so
passing the object does not explain its own retention. Weak hash-table
handles never contribute strong edges. A path through another strong
reference still counts.

The limit counts root entries and outgoing edges, including repeats.
The maximum is 250,000 with a 50 ms time budget checked every 128
entries. Very long paths show the root and the last 63 edges. Each
result reports work, distinct objects and search time in microseconds.
The time budget is cooperative. Scheduling and allocation can extend
the pause. Reaching a limit or finding no path among the inspected
roots cannot establish that an object is collectible.
