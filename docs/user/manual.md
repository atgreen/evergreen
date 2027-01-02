# The EGCL manual

This manual shows how to run, develop, tune and deliver programs with
Evergreen Common Lisp (EGCL). It covers Linux x86-64, the development
target. The examples were checked against a `make` build.
Examples write `egcl` for `target/release/egcl` or an installed copy.

- [Running EGCL](#running-egcl)
- [Developing programs](#developing-programs)
- [Tuning performance](#tuning-performance)
- [Threads and shared data](#threads-and-shared-data)
- [Input and output](#input-and-output)
- [Calling C](#calling-c)
- [Delivering programs](#delivering-programs)

## Running EGCL

```
egcl [--noinform] [--no-color] [--no-init] [--no-sysinit] [--no-userinit] [--sysinit FILE] [--userinit FILE]
egcl [--no-init] {--load FILE | --eval FORM | -e FORM} ...
egcl --image APPLICATION [-- ARGUMENT ...]
egcl --version
```

`egcl --help` lists every option. The others are for compiler
development. They are described in the [compiler preview](../developer/preview.md).

### The REPL

With no arguments, `egcl` starts the REPL. On a terminal it prints a
banner and a prompt. The prompt names the current package.

```lisp
CL-USER> (defun bump (x) (+ x 1))
BUMP
CL-USER> (bump 41)
42
```

In `CL-USER`, type `(exit)` to leave the REPL. You can also type
`:quit` on its own line or press Ctrl-D.
`--noinform` hides the banner. With input from a pipe, EGCL prints no
banner and no prompts, only the values:

```sh
echo '(+ 40 2)' | egcl
```

An error at the prompt prints its message. The session goes on.

On a terminal the REPL colours its prompt, warnings, errors and
debugger, using the 16 standard colours so they follow your terminal's
theme. Printed values stay plain. Set `NO_COLOR` (any non-empty value),
pass `--no-color`, or use `TERM=dumb` to turn colour off. `FORCE_COLOR`
or `CLICOLOR_FORCE` turns it on even when output is not a terminal. In
Lisp, `egcl-ext:*repl-color*` is `:auto`, `t` or `nil`.

### Running a file

`--load FILE` loads Lisp source or a FASL. `--eval FORM` (or `-e FORM`)
evaluates a form and prints its values. You can repeat both options.
EGCL runs them in order, in one session, and then exits.

```sh
egcl --load setup.lisp
egcl --no-init --eval '(defparameter *x* 40)' --eval '(+ *x* 2)'
```

The second command prints `*X*` and then `42`. A file loaded this way is a script.
Write a file `hello.lisp`:

```lisp
(format t "Hello from ~A~%" (lisp-implementation-type))
```

Run it with `egcl --load hello.lisp`. It prints
`Hello from Evergreen Common Lisp`. EGCL does not yet skip a `#!`
line, so a script cannot start with one. Run it through `egcl --load`.

`(egcl-ext:raw-command-line-arguments)` returns the whole command line
as a list of strings, starting with the program name. After the last
`--load` or `--eval`, use `--` to pass arguments to your program. For
example, `egcl --load hello.lisp -- "two words" --eval` leaves both
arguments after the separator untouched. The raw list includes the
separator itself.

### Exit status

| Status | Meaning |
|---|---|
| 0 | Normal completion |
| 1 | An unhandled error in `--load` or `--eval`, or a bad option |
| N | `(egcl-ext:exit :code N)` or `(uiop:quit N)` |

Call `(egcl-ext:exit)` on the main thread to exit successfully. The
optional `:code` argument takes a fixnum. The shell receives its low
eight bits. EGCL runs `unwind-protect` cleanups before returning to the
shell and skips later command-line forms.

An unhandled error in batch mode prints its message on standard error
and stops at once. Later options do not run.

### Init files

The REPL loads `/etc/egclrc` and then `~/.egclrc` before it reads any
input, as SBCL loads `~/.sbclrc`. These options change that:

| Option | Effect |
|---|---|
| `--no-init` | Skip both files |
| `--no-sysinit`, `--no-userinit` | Skip one file |
| `--sysinit FILE`, `--userinit FILE` | Load FILE in its place |

Batch mode (`--load` and `--eval`) never reads init files. To use your
init file in a script, load it first: `egcl --load ~/.egclrc --load app.lisp`.

### Environment variables

| Variable | Use |
|---|---|
| `EGCL_GC` | `timber` (default), `grove` (experimental background marking), `grove-mark` (no old evacuation) or `grove-live` (incremental live tracing). See [collector modes](../developer/concurrent-gc.md). |
| `EGCL_GC_WORKERS` | Maximum participants in large paused collections, 1 by default and up to 16. |
| `EGCL_HEAP_MAX` | Heap limit, such as `256M`. Past it, allocation signals `STORAGE-CONDITION`. |
| `EGCL_AUTO_T2` | `0` turns off [automatic promotion](#tiers) |
| `EGCL_IMAGE_REPORT` | File for the [size report](#size-report) of a saved image |
| `EGCL_WORKER_START` | `eager` starts the compiler thread at startup |
| `EGCL_PERF_MAP`, `EGCL_PERF_JITDUMP` | Write symbol files for [Linux perf](#linux-perf) |

## Developing programs

### Libraries with ASDF and ocicl

ASDF 3.3.7 and UIOP are built in. `(asdf:asdf-version)` returns
`"3.3.7"`. ASDF finds systems under `~/common-lisp/` and in the usual
source registry. Load one with `asdf:load-system`:

```lisp
(asdf:load-system "my-system")
(asdf:load-asd (truename "my-system.asd"))
```

[ocicl](https://github.com/ocicl/ocicl) installs libraries for you. Run
`ocicl setup` once. It prints a few lines of Lisp. Put them in
`~/.egclrc`. Then install a library and use it:

```sh
ocicl install alexandria
egcl
```

```lisp
CL-USER> (asdf:load-system :alexandria)
T
CL-USER> (alexandria:iota 3)
(0 1 2)
```

Many libraries need small ports for EGCL. The pinned ports that the
tests use are listed in `tests/asdf/ports/ocicl.csv`. See
[ASDF compatibility](../../tests/asdf/README.md) for how to install them.

### Compiling files

`compile-file` writes a native FASL next to the source. `load` runs it
without compiling again.

```lisp
(compile-file "greet.lisp")     ; Write greet.fasl.
(load "greet.fasl")
```

Give `load` the full file name. `(load "greet")` does not add a type.

EGCL prints the source path, the FASL path and the time for each
file. `(compile-file "greet.lisp" :verbose nil)` is silent. To silence
ASDF, bind `*compile-verbose*` to `nil` around `asdf:load-system`.
`:print t` prints a line for each top-level form.

ASDF keeps its FASLs under `~/.cache/common-lisp/`, in a directory named
for the EGCL version and build. A new build compiles them again.

### The debugger and BREAK

At the terminal REPL, `BREAK`, `INVOKE-DEBUGGER` and unhandled errors
let you inspect the stack before it unwinds. Type a restart number to
invoke that restart. Enter or `abort` returns to the REPL. Input from a
pipe and batch actions such as `--load` keep their usual error handling.

```lisp
CL-USER> (defun half (x) (declare (optimize (debug 2))) (break "pause") (/ x 2))
HALF
CL-USER> (half 84)

Debugger invoked on SIMPLE-CONDITION: pause
Thread main thread
  0  (HALF 84)  [definition 1 +633] [T1]
Restarts:
  0: [CONTINUE] Return from BREAK.
Frame 0 | help, restart number or Enter for top level: 0
42
```

| Command | Action |
|---|---|
| `bt` | Show the first 30 frames of the selected stack, innermost first |
| `frame N`, `up`, `down` | Select a frame by number, move to its caller, or move to its callee |
| `specials` | Show dynamic bindings made by the selected frame, innermost first |
| `locals` | Show current lexical values for the selected `DEBUG 3` frame on the stopped stack |
| `source` | Show the selected source form and its position, or the definition location when available |
| `step`, `next`, `out` | At a source stop, step into a call, step over it, or run to the next body form in a caller |
| `continue` | Invoke the CONTINUE restart |
| `retry` | Unwind to the selected frame and run its body again with the original arguments |
| `breakpoints` | List active breakpoints |
| `threads`, `thread N` | List native threads or capture a thread at its next poll |
| `fibers`, `fiber N` | List fibers with their state and carrier, or inspect a suspended fiber |
| `restarts`, `N` | List the original restarts or invoke one by number |
| `help`, `?` | Show all commands |

A worker can call `BREAK` while the terminal REPL evaluates a form.
For example, try the following and use `bt`, then `0`, in the worker.

```lisp
(egcl-thread:join-thread
 (egcl-thread:make-thread (lambda () (break "Paused") 42) :name "worker"))
```

Concurrent stops take turns at the prompt. A running fiber displays
its own stack and name alongside its carrier. Enter or `abort` signals
an error in the stopped worker. Unhandled worker errors still follow
the normal thread or fiber join protocol.

The `[T1]` or `[T2]` label identifies the code running at the stop, even
after promotion or redefinition. At a mapped poll inside a named call
inlined by x86-64 T2, the debugger also shows the logical callers.
For example, one physical frame can appear as three entries.

```text
  0  (INNER ...)  [inlined] [T2] [op 5]
  1  (MIDDLE ...)  [inlined] [T2] [op 3]
  2  (OUTER ...)  [definition 1 +345] [T2] [op 7]
```

Select each with `frame N` or `up` and type `source`. The operation
number identifies the loop in `INNER` and the call site in each caller.
Forms compiled in this session can include the file, line and column
(counting from 1). Redefining a function makes the old mapping
unavailable. FASLs omit the operation-to-form table. A `DEBUG 3` FASL
keeps its separate stepping locations.

Inlined entries have no independent arguments, locals, dynamic bindings
or retry target. Other optimizations and stops without a poll mapping
continue to show just the physical frames.

Use `specials` on the stopped thread or fiber at any debug level. For
example, enter these forms at the REPL.

```lisp
(defvar *stage* :global)
(defun inner () (let ((*stage* :inner)) (break "pause") *stage*))
(defun outer () (let ((*stage* :outer)) (list (inner) *stage*)))
(outer)
```

Type `specials` to see `*STAGE* = :INNER`, then `up` and `specials` to
see `*STAGE* = :OUTER`. Type `continue` to get `(:INNER :OUTER)`. The
command lists bindings established in that frame, including shadowed
values. An unbound `PROGV` entry reads `<unbound>`. Peer snapshots
omit dynamic bindings.

The thread and fiber numbers belong to this debugger session. Selecting
a peer captures up to 200 frames. It can resume while you browse the
snapshot. Select the thread marked `current` to return to the original
stack. Restarts always run in the context that entered the debugger.
The debugger stops waiting after two seconds if a thread cannot reach
a poll. In Lisp, use `(egcl-thread:print-thread-backtrace thread :timeout 2)`
to set the same limit.

Calling `egcl-ext:compute-backtrace` or printing the current thread's
backtrace inside an interrupt handler or an FFI callback starts at
the suspended Lisp caller. The handler can inspect that stack before
returning. Queued interrupts still run in order after it returns.

`(declare (optimize (debug 2)))` keeps a function's frame when it
makes a tail call, and retains its entry arguments on the stopped stack.
The debugger prints `...` when arguments are unavailable, including on
remote stacks. When only the current definition
is available, its location can refer to a newer definition.

Use `DEBUG 3` when you need to see how a variable changed. For example,
try this at the terminal.

```lisp
(defun inspect-total (n)
  (declare (optimize (debug 3)))
  (let ((total 10))
    (incf total n)
    (decf n)
    (break "Check total")
    total))
(inspect-total 7)
```

The call still shows `(INSPECT-TOTAL 7)`. Type `locals` to see `N = 6`
and `TOTAL = 17`, then `0` to continue. The readers for these values
add work to each instrumented scope. Use this setting selectively.
It covers named lexical parameters and bindings in the bodies of
`LET`, `LET*` and `MULTIPLE-VALUE-BIND` in a `DEFUN`. Special variables,
anonymous frames and peer snapshots have no lexical readout.

Use `retry` on a stopped `DEBUG 3` function with only required lexical
parameters. For example, select the caller with `up` and type `retry`.
The debugger unwinds intervening calls, runs their `UNWIND-PROTECT`
cleanups, and starts a fresh attempt in the selected activation.
This runs the original body with its entry arguments, even if a
parameter was assigned a new value. Changes to objects, files and
other side effects persist and may happen again. Peer snapshots and
functions with optional, rest, keyword, auxiliary, special or
dynamic-extent parameters do not support retry.

### TRACE, STEP and DESCRIBE

`TRACE` prints each call and its return values, indented by depth:

```lisp
CL-USER> (defun fact (n) (if (< n 2) 1 (* n (fact (1- n)))))
FACT
CL-USER> (trace fact)
(FACT)
CL-USER> (fact 3)
  0: (FACT 3)
    1: (FACT 2)
      2: (FACT 1)
      2: FACT returned 1
    1: FACT returned 2
  0: FACT returned 6
6
```

`(untrace fact)` stops tracing FACT, and `(untrace)` stops tracing all
functions. `(trace)` lists the traced functions.

Use `STEP` at the terminal to pause before the first instrumented
body form reached during evaluation. Compile the functions you want to
visit with `DEBUG 3`.

```lisp
(defun adjust (n)
  (declare (optimize (debug 3)))
  (incf n)
  (* 2 n))
(step (adjust 20))
```

Type `next` to execute the increment. Now `locals` shows `N = 21`.
Type `continue` to finish and return 42. Calls without instrumentation
and input from pipes run normally.

To stop on subsequent calls, use `(egcl-ext:set-breakpoint 'adjust)`.
For a source file use `(egcl-ext:set-breakpoint "example.lisp" 12)`
with the one-based line of the opening parenthesis of a body form.
Use the same arguments with `egcl-ext:clear-breakpoint` to remove it,
or `(egcl-ext:clear-breakpoints)` to remove all breakpoints.

Stops cover the original list forms in a `DEFUN` body and the bodies
of its `LET`, `LET*` and `MULTIPLE-VALUE-BIND` forms. Nested argument
expressions and compiler-generated forms have no separate stop.
Line locations come from the file read by `LOAD` or `COMPILE-FILE`.
Recompile after edits. Breakpoints apply across threads and fibers.
Step commands resume the execution that stopped, even when you are
looking at another stack. A breakpoint inside a call still interrupts
`next` or `out`.

`DESCRIBE` prints an object and its type. For a CLOS instance it also
prints the slots. `APROPOS` and `APROPOS-LIST` find symbols by name.

### Finding where time goes

**TIME.** `(time form)` evaluates the form once and prints the elapsed
time, CPU time, GC time and bytes allocated. It returns the form's values.

```lisp
CL-USER> (time (make-list 3))
4 us elapsed, 10 us CPU, 0 us GC, 48 bytes allocated
(NIL NIL NIL)
```

The times are in microseconds. CPU time covers the whole process, so
other threads count. For a small operation, time a loop.

**EGCL-PROFILE.** The built-in statistical profiler samples Lisp stacks
while a form runs. It needs no other tools.

```lisp
(defun hot (n) (let ((s 0)) (dotimes (i n s) (setf s (logand (+ s i) #xffff)))))
(defun driver () (loop repeat 50 sum (hot 1000000)))
(egcl-profile:with-profiling (:interval 0.002 :report :flat)
  (driver))
```

The flat report lists functions by the samples taken in them:

```
24 samples over 0.053 s, every 0.0020 s (24 asked, 0 dropped, 0 unwalkable)
  Self  Self% Observed  Total Total%    T2%  Function
    24  100.0       24     24  100.0    0.0  COMMON-LISP-USER::HOT
     0    0.0        0     24  100.0    0.0  COMMON-LISP-USER::DRIVER
```

`WITH-PROFILING` keeps the last profile in `egcl-profile:*profile*`.
Query it, save it or view it in [Speedscope](https://www.speedscope.app):

```lisp
(egcl-profile:report egcl-profile:*profile* :type :graph)
(egcl-profile:callers egcl-profile:*profile* 'hot)   ; (("COMMON-LISP-USER::DRIVER" . 24))
(egcl-profile:write-speedscope egcl-profile:*profile* "run.speedscope.json")
```

The [profiler reference](runtime-tools.md#sample-lisp-call-stacks)
explains the options, threads and safepoint bias.

**Events.** EGCL can record runtime events, such as code installation
and collections, with their durations:

```lisp
(egcl-ext:events-reset)
(egcl-ext:events-start)
(defun tiny (x) (1+ x))
(egcl-ext:events-stop)
(egcl-ext:events-summary)
```

The summary prints a count and total time for each kind of event.
`(egcl-ext:events-report)` lists each event, and `egcl-ext:events-json`
writes JSON. See [recording events](runtime-tools.md#find-where-time-went).

### Linux perf

Set `EGCL_PERF_MAP=1` and EGCL writes `/tmp/perf-PID.map`. `perf` then
names Lisp functions in its reports, with their tier:

```sh
EGCL_PERF_MAP=1 perf record -e cpu-clock:u -- egcl --no-init < workload.lisp
perf report --stdio
```

A line in the report looks like this:

```
    33.54%  egcl     [JIT] tid 1349272  [.] T1:COMMON-LISP-USER::HOT
```

`EGCL_PERF_JITDUMP=1` writes a jitdump file for `perf inject --jit`,
which lets perf annotate the machine code. See
[Linux perf](runtime-tools.md#linux-perf).

## Tuning performance

### Tiers

EGCL compiles every function to machine code. It has two compilers:

- **T1** is fast. It translates each form with templates. New code
  starts in T1.
- **T2** optimizes. It uses the types and calls seen at run time. A
  guard checks each assumption. If a guard fails, the function goes
  back to T1 with the same Lisp values.

In the REPL, EGCL counts calls and loop iterations. Between inputs it
sends hot named functions to a compiler thread. Later calls use the T2
code. The first long input can run entirely in T1.

```lisp
CL-USER> (defun bump (x) (+ x 1))
BUMP
CL-USER> (dotimes (i 20000) (bump i))
NIL
CL-USER> (egcl-ext:function-tier 'bump)
2
```

If the tier is still 1, wait a moment and ask again. The compiler
thread may still be working. Set `EGCL_AUTO_T2=0` to turn promotion off.

`make release` builds an EGCL whose own library is compiled with T2
ahead of time, on Linux x86-64 and s390x. Your code still starts in T1.
On s390x a library function the T2 backend cannot compile stays in T1.

### Why a function stays in T1

`egcl-ext:explain-optimization` reports a function's state:

```lisp
CL-USER> (egcl-ext:explain-optimization 'bump)
(:TIER 2 :INVOCATIONS 20000 :CODE-BYTES 253 :REASON :OPTIMIZED :ARITY (1 . 1))
```

| `:REASON` | Meaning |
|---|---|
| `:OPTIMIZED` | Calls run T2 code. |
| `:RESIDENT-BASELINE` | Calls run T1 code. It is not hot enough yet, or T2 does not support it. |
| `:BASELINE-INSTALLED` | Calls still run T1 code. |
| `:ENTRY-COUNTER-DISABLED` | This build does not count calls. |

`egcl-ext:function-invoke-count` returns the T1 call count. The [tiering guide](../developer/tiering.md) describes the rules in detail.

### Reading the machine code

`disassemble` prints the code that calls to a function run now. The
header names the tier. After promotion, the same call shows the T2
code.

```lisp
CL-USER> (disassemble 'bump)
; COMMON-LISP-USER::BUMP T1 x86-64 (347 bytes)
  +0000:  push rbp
  +0001:  mov rbp,rsp
  ...
; (+ X 1)
  +0066:  mov rax,2                         ; resume Before 2, resume Before 3
  ...
```

A line such as `; (+ X 1)` names the source form that the following
instructions come from. Forms are shown for code compiled in the
running session, such as REPL input, LOAD of a source file and
COMPILE, but not for code loaded from a FASL. Comments after an
instruction mark safepoint polls, call returns and the points where
code can leave T2 for T1 (`resume`). `disassemble` takes a function name, a
function, a `(setf name)` or a lambda expression. Listings are
available on Linux x86-64 and s390x. On other platforms it prints a note
and returns NIL.

## Threads and shared data

### Threads

`EGCL-THREAD` has native threads, mutexes, condition variables and
semaphores. Its names follow SBCL's `SB-THREAD`.

```lisp
(egcl-thread:join-thread
 (egcl-thread:make-thread (lambda () (+ 1 2)) :name "adder"))   ; => 3

(defvar *lock* (egcl-thread:make-mutex :name "counter"))
(egcl-thread:with-mutex (*lock*)
  :inside)
```

A new thread sees global values, not its creator's dynamic bindings.
`egcl-thread:interrupt-thread` runs a function in another thread.

### Mailboxes, queues and gates

`EGCL-CONCURRENCY` has thread-safe mailboxes, queues, gates and
semaphores, like SBCL's `SB-CONCURRENCY`:

```lisp
(let* ((box (egcl-concurrency:make-mailbox))
       (worker (egcl-thread:make-thread
                (lambda () (egcl-concurrency:send-message box (* 6 7))))))
  (egcl-thread:join-thread worker)
  (egcl-concurrency:receive-message box))   ; => 42
```

### Atomic updates

`egcl-ext:atomic-incf` and `egcl-ext:atomic-decf` change a fixnum place.
`egcl-ext:cas` stores a new value only when the place still holds the
expected one, compared with `EQ`. All three return the old value.

```lisp
(defparameter *box* (list 0))
(egcl-ext:atomic-incf (car *box*))        ; => 0, stores 1
(egcl-ext:atomic-incf (car *box*) 5)      ; => 1, stores 6
(egcl-ext:cas (car *box*) 6 :done)        ; => 6, stores :DONE
```

Four threads that each add 10,000 to one counter leave it at exactly
40,000:

```lisp
(let* ((counter (list 0))
       (threads (loop repeat 4
                      collect (egcl-thread:make-thread
                               (lambda ()
                                 (dotimes (i 10000)
                                   (egcl-ext:atomic-incf (car counter))))))))
  (mapc #'egcl-thread:join-thread threads)
  (car counter))                          ; => 40000
```

## Input and output

### Sockets

`EGCL-SOCKETS` has TCP, UDP and name lookup. This example starts a
server thread that answers one line in upper case:

```lisp
(defparameter *listener* (egcl-sockets:socket-listen "127.0.0.1" 0))
(defparameter *port* (nth-value 1 (egcl-sockets:socket-local-name *listener*)))
(defparameter *server*
  (egcl-thread:make-thread
   (lambda ()
     (let ((conn (egcl-sockets:socket-accept *listener* :element-type 'character)))
       (write-line (string-upcase (read-line conn)) conn)
       (egcl-sockets:socket-close conn)))))
(let ((client (egcl-sockets:socket-connect "127.0.0.1" *port* :element-type 'character)))
  (write-line "hello" client)
  (finish-output client)
  (prog1 (read-line client) (egcl-sockets:socket-close client)))   ; => "HELLO"
(egcl-thread:join-thread *server*)
(egcl-sockets:socket-close *listener*)
```

Port 0 asks the system for a free port. A character stream uses UTF-8.
Call `finish-output` to send buffered output. The
[sockets guide](sockets.md) shows TCP and UDP usage and explains timeouts and errors.

### Processes

Use UIOP to run programs. `uiop:run-program` waits for the program and
can capture its output:

```lisp
(uiop:run-program '("echo" "hi") :output :string)               ; => "hi" and a newline
(uiop:run-program "printf 'a\\nb\\n' | wc -l" :output :string)  ; A string runs through the shell.
(handler-case (uiop:run-program '("false"))
  (uiop:subprocess-error (c) (uiop:subprocess-error-code c)))   ; => 1
```

`egcl-ext:run-program` is the primitive under it. It returns the exit
code, the standard output and the standard error:

```lisp
(egcl-ext:run-program '("echo" "direct"))   ; => 0, "direct" and a newline, ""
```

`uiop:launch-program` and `egcl-ext:launch-program` run a program in the
background, with pipes to its input and output:

```lisp
(let ((p (uiop:launch-program '("sort") :input :stream :output :stream)))
  (write-line "b" (uiop:process-info-input p))
  (write-line "a" (uiop:process-info-input p))
  (close (uiop:process-info-input p))
  (list (read-line (uiop:process-info-output p))   ; => "a"
        (uiop:wait-process p)))                    ; => 0
```

The [processes reference](processes.md) lists the `EGCL-EXT:PROCESS-*`
functions, environments, working directories and limits.

### The terminal

`EGCL-TERMINAL` puts the terminal in raw mode, reads keys and reports the
window size and display widths:

```lisp
(egcl-terminal:terminal-size)                 ; => rows, columns, or NIL, NIL
(egcl-terminal:string-display-width "日本")   ; => 4
```

See [terminal control](terminal.md) for raw mode and `READ-KEY`.

## Calling C

`EGCL-FFI` calls C functions. Give the return type, the argument types
and the arguments:

```lisp
(egcl-ffi:foreign-call (egcl-ffi:foreign-symbol-pointer "abs") :int '(:int) '(-42))   ; => 42

(defparameter *libm* (egcl-ffi:load-foreign-library "libm.so.6"))
(egcl-ffi:foreign-call (egcl-ffi:foreign-symbol-pointer "cos" *libm*)
                       :double '(:double) '(0d0))                                     ; => 1.0d0
```

`foreign-alloc`, `foreign-free` and `mem-ref` manage C memory:

```lisp
(defparameter *buf* (egcl-ffi:foreign-alloc 16))
(setf (egcl-ffi:mem-ref *buf* :int32 0) 7)
(egcl-ffi:mem-ref *buf* :int32 0)   ; => 7
(egcl-ffi:foreign-free *buf*)
```

EGCL checks accesses to memory from `foreign-alloc`. A use after free
signals `EGCL-FFI:FFI-ERROR`. It cannot check memory that C allocated.
On Linux and Windows x86-64 and Linux s390x and ppc64le,
`egcl-ffi:make-callback` gives C a pointer to a Lisp function. If the callback
fails during a foreign call, EGCL reports `EGCL-FFI:FFI-ERROR` after C returns.
A pinned CFFI fork loads on EGCL, but its full test suite has not yet completed.
See the [foreign function guide](ffi.md) for target support and lifetime rules,
and the [developer FFI notes](../developer/ffi.md) for CFFI validation status.

## Delivering programs

### Saving an application

`egcl-ext:save-lisp-and-die` saves the running Lisp as an executable.
At startup the executable calls a function you choose, the *toplevel*.
The process exits when it returns.

You can save from the REPL, from `--load` and from a program compiled
with `--cold-file`, including after loading systems with ASDF.

Write `hello.lisp`:

```lisp
(defun start ()
  (let ((name (or (second (egcl-ext:raw-command-line-arguments)) "world")))
    (format t "Hello, ~A!~%" name)))

(egcl-ext:save-lisp-and-die "hello" :executable t :application t
                            :toplevel #'start)
```

Build and run it:

```sh
egcl --load hello.lisp
./hello Ada
```

The last command prints `Hello, Ada!`. The executable needs no source,
SBCL or EGCL installation. Saving again replaces an existing file, as
SBCL does.

Do not run `strip` on a saved executable. Even `strip --strip-debug`
can discard the Lisp image appended to the native launcher. The default
release build removes native debug information before attaching the image.

| Option | Meaning |
|---|---|
| `:toplevel FUNCTION` | Call FUNCTION with no arguments at startup |
| `:application t` | Save an application. It needs `:toplevel`. |
| `:executable t` | Write a runnable executable. With `nil`, run the image with `egcl --image FILE`. |
| `:strip-docstrings t` | Drop all docstrings and push `:EGCL-NO-DOCSTRINGS` onto `*FEATURES*` |
| `:report FILE` | Write a [size report](#size-report) of the saved image to FILE |

Functions in `egcl-ext:*init-hooks*` run at startup, before the
toplevel. Use them to reopen files and libraries. Close open files
before you save. Threads do not survive the save.

### Size report

`:report FILE` lists the bytes of the saved image by category. When
something else calls `save-lisp-and-die`, as `asdf:make` does, set the
environment variable `EGCL_IMAGE_REPORT` to the file name instead:

```sh
EGCL_IMAGE_REPORT=app.sizes egcl --no-init --eval '(asdf:make :app)'
```

The report has these tables. Each row gives bytes, the share of the
file, a count where one applies, and the category.

| Table | Contents |
|---|---|
| Sections | Every byte of the file, once: the runtime, compiled code and its records, heap tables and heap objects by kind. The rows add up to the file size. |
| Details | Bytes already counted in a section, such as strings and octet vectors whose contents repeat another. |
| Native code | The text of all compiled functions, and how much of it repeats the text of another function. A repeat under a name that already has that text means the function was defined twice. A repeat under another name is a different function with the same code. |
| Native code by package | Text by the package in each function's name. Functions with no name, such as top-level forms, are one row. |
| Largest functions | The 25 largest, counting all copies of the same text together. |

The native code tables appear on Linux x86-64, where the image keeps
compiled text as written. On other systems the image compresses code
and its records together, and the report has one row for both.

A report that cannot be written is an error, after the image itself
has been saved.

### Carrying files

Add `"egcl-embed-asdf"` to your system's `:defsystem-depends-on` to
declare assets alongside Lisp sources. The [extension guide](../../lib/egcl-embed/README.md)
shows how to use `:embedded-file` and how to select parts of an
`:embedded-tree` with `:only`. Load the system before saving the application.

`egcl-ext:embed-file` copies a file into the saved executable. `OPEN`,
`PROBE-FILE`, `DIRECTORY` and `FILE-WRITE-DATE` find it at its virtual name:

```lisp
(defun show ()
  (with-open-file (in "/app/greeting.txt")
    (write-line (read-line in))))

(defun main ()
  (egcl-ext:embed-file "/app/greeting.txt" "greeting.txt")
  (egcl-ext:save-lisp-and-die "greeter" :executable t :application t
                              :toplevel #'show))
```

The program reads the file even after you delete `greeting.txt`.
Child processes and C code do not see embedded files. Anyone who can
read the executable can read them. `egcl-ffi:embed-foreign-library`
carries shared libraries the same way. See
[embedding files](runtime-tools.md#carry-a-file-in-an-executable).

### Packages for Linux distributions

`make packages` builds a `.deb` for Ubuntu and a source RPM for Fedora.
The [packaging guide](../../packaging/linux/README.md) lists what it needs
and how to check the result.
