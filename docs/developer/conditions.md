# Lisp condition system and debugger

Required for R2. Implement in Lisp using special binding, ordinary calls, catch and throw, lexical exits and cleanup from [the ABI](abi.md). Keep handler and restart clusters in fiber-local dynamic bindings. No dedicated calling convention or frame layout is required.

1. SIGNAL walks matching handler clusters newest first, source order within a cluster. Invoke in the signalling environment with the entire current cluster and more recent handlers hidden during that invocation. Returning declines and search continues. Restore visibility on every path. SIGNAL returns NIL if unhandled. HANDLER-CASE transfers before running the clause, including correct :no-error multiple values. IGNORE-ERRORS returns NIL and the condition on error.
2. Implement condition classes and subtype dispatch, DEFINE-CONDITION, MAKE-CONDITION, slots, inherited defaults and reports, simple format designators and standard accessor functions. Bootstrap their class identities before exposing user signals. ERROR enters the debugger if unhandled. CERROR offers CONTINUE. WARN offers MUFFLE-WARNING and otherwise reports to *ERROR-OUTPUT*. Honor *BREAK-ON-SIGNALS*, BREAK, INVOKE-DEBUGGER and dynamic suppression of *DEBUGGER-HOOK* during hook invocation. Interactive debugger offers active restarts and evaluated input in the stopped context. Batch mode reports and transfers to a host boundary, running cleanup.
3. RESTART-BIND invokes functions in place. RESTART-CASE transfers to a clause outside the binding. Support named, anonymous and shadowed restarts, object identity, :test, :report, :interactive in RESTART-CASE and their -function counterparts in RESTART-BIND, WITH-CONDITION-RESTARTS, implicit associations, COMPUTE-RESTARTS, FIND-RESTART, INVOKE-RESTART and INVOKE-RESTART-INTERACTIVELY. WITH-SIMPLE-RESTART and ABORT, CONTINUE, MUFFLE-WARNING, STORE-VALUE and USE-VALUE must follow their individual absent-restart behavior. Test ASSERT and CHECK-TYPE retry and place evaluation.
4. Require the ANSI condition hierarchy including arithmetic, cell, control, file, package, parse, print, program, reader, storage, stream and type errors, warnings and their subclasses. Test signaling from generated type checks, arity, missing functions, reader, streams and allocation. Exercise condition construction during bootstrap separately from normal execution. An early boot failure reports the failing phase and terminates initialization. Never substitute a string-only error for a running Lisp condition.

## Bootstrap implementation

The cross-compiler keeps each class's direct slots, parents, defaults
and report. It computes the class precedence list from local precedence
constraints with the rightmost direct subclass tie break. Merging the
already inherited definitions of each parent in turn would incorrectly
promote a shared ancestor over a more specific sibling. Compile-only
classes live in the source session. The native constructor table
contains only loadable definitions.

The defining session compiles nonliteral initializers and report
functions. Constructors call those helpers under the current dynamic
bindings. One default argument is evaluated once per missing key,
including when several slots use it. For slots with several initarg
names, the leftmost matching caller argument wins, including NIL.
The local SBCL condition implementation evaluates a shared default
separately per slot. The EGCL regression deliberately checks a single
evaluation.

The preview stores instance fields in a traced vector of alternating
slot names and values. An inaccessible symbol marks an unbound slot.
SLOT-VALUE writes and generated writers use the normal vector barrier.
Known condition names use an ancestry lookup. Other handler types use
the normal TYPEP transform at the binding site, including DEFTYPE
aliases and compound tests. The dispatcher hides the current cluster
before it runs a predicate or handler. The [condition regression](../../tests/preview/conditions.lisp)
signals a warning from inside SATISFIES and checks that only the outer
cluster sees it. Handler expressions run once when establishing the
binding, even when the predicate runs repeatedly.

The MOP library builds class objects from the condition plans in parent
order. Resident definitions and FASL load actions also publish the class
before a reader needs it. Condition fields retain their own storage.
Reading an unbound field through a reader or SLOT-VALUE calls the
SLOT-UNBOUND generic function with the class, object and slot name.
The standard primary method signals UNBOUND-SLOT, a CELL-ERROR carrying
the original instance and name. A specialized method can return a value
without binding the slot. Only its primary value reaches the reader.
The [slot regression](../../tests/preview/condition-inheritance.lisp) covers
both storage paths. The [saved REPL test](../../tests/asdf/repl.py) checks
class identity after loading a source-free FASL. Updating parent links
on a changed condition definition remains open in eg2-j4d7.

The x86-64 CAR and CDR failure paths signal TYPE-ERROR with the
offending object and LIST as its expected type when the condition
library is linked. The [list failure test](../../tests/preview/conditions.lisp)
checks that a handler sees the original object before UNWIND-PROTECT
cleanup and that the receiving clause sees the cleanup's effects.

In the x86-64 resident compiler, failed structure guards call a Lisp
TYPE-ERROR handler before allocation or mutation. A wrong receiver
reports the structure name. A bad field reports its declared type,
including narrower child constraints when using a parent's writer.
A read-only override accepts no replacement value and reports NIL as
the expected type. The cold path reloads the original argument from
its stack home because a range check can subtract the lower bound.
The [structure tests](../../tests/asdf/structures.py) exercise both
direct FASL installation and re-emission after layout relocation.

CHAR-CODE requires CHARACTER. CODE-CHAR requires an integer from zero
through #x10FFFF inclusive. Both x86-64 guards preserve the original
datum until the failure branch. Surrogate code points are in range
and return NIL. The conversion tests exercise the two endpoints and
run with forced collection in T1 and allocated T2.

The number library signals DIVISION-BY-ZERO under ARITHMETIC-ERROR for
/, TRUNCATE, REM, FLOOR, CEILING, ROUND and MOD. ARITHMETIC-ERROR-OPERATION
names the public function. ARITHMETIC-ERROR-OPERANDS retains its inputs
before reducing ratios or folding successive divisions. Only the failure
path builds the operand list. Both signs of floating zero are divisors
that signal. This does not extend valid rounding operations to floats
or add complex arithmetic. Invalid arguments to / report NUMBER, and
the rounding and remainder functions report REAL.

On x86-64, linked ADD, SUB, RATIONAL-PRODUCT and RATIONAL-DIVIDE
dispatch to Lisp on overflow or numeric helper failure. Invalid operands
report TYPE-ERROR with expected type NUMBER. NUMERATOR and DENOMINATOR
pass their one original argument and report expected type RATIONAL
for a non-rational input. A valid ratio whose requested component
exceeds the fixnum range signals ARITHMETIC-ERROR pending bignums.
Storage exhaustion bypasses numeric condition dispatch.

### Floating-point traps on Linux x86-64 and AArch64

For ordinary single and double arithmetic, overflow, invalid operation
and division by zero signal FLOATING-POINT-OVERFLOW,
FLOATING-POINT-INVALID-OPERATION and DIVISION-BY-ZERO by default.
For example, 0d0 / 0d0 is invalid, while 1d0 / -0d0 divides by zero.
Infinity plus a finite value and quiet NaN propagation need no exception.
Underflow and inexact remain masked for ordinary arithmetic. Exact division
by zero always signals.

For finite arguments, `EXP` and `EXPT` preserve representable subnormal
results. When a nonzero result rounds to zero, they return that zero,
including its sign, as SBCL does by default. Add `:UNDERFLOW` to the
float traps to make them signal `FLOATING-POINT-UNDERFLOW` instead.
Invoke `CONTINUE` to use the rounded zero. The `:UNDERFLOW` trap applies
only to `EXP` and `EXPT`. Ordinary arithmetic never signals underflow,
even when the trap is enabled.

```lisp
(let ((saved (egcl-ext:float-traps)))
  (unwind-protect
      (progn
        (egcl-ext:set-float-traps '(:invalid :overflow))
        (/ 1d0 0d0))                 ; positive infinity
    (egcl-ext:set-float-traps saved)))
```

The setting belongs to the current execution. Threads and fibers copy
the initial setting and can change it independently. NIL masks all of
them. The default is `(:INVALID :DIVIDE-BY-ZERO :OVERFLOW)`.

On AArch64, Lisp runs with hardware exceptions masked. When a scalar
operation returns a nonfinite result, the runtime repeats the operation
at the same precision with a cleared FPSR. It reads the invalid,
divide-by-zero and overflow flags, restores the previous FPSR and
reports only exceptions enabled for this execution. This distinguishes
a valid infinite input from overflow and a quiet NaN from invalid
arithmetic.

On x86-64 the signal handler redirects a synchronous fault inside the active
machine-code range to its local exit. The runtime restores MXCSR before
Lisp receives the condition with the binary operation and operands.
When SIGFPE already has a handler at installation, or is blocked on
first use on a thread, EGCL uses masked scalar arithmetic and reads the
exception flags. Embedders must keep that disposition and mask stable
after initialization. Other architectures retain checked arithmetic.

T1 reloads operands from frame homes. Unspecialized register-allocated
T2 undoes a wrapped add or subtract using the intact right operand,
and saves both arguments only across the noncollecting slow helper.
A speculative guard may instead exit to T1 before the operation.
The x86-64 template test checks both recovered operands directly and
compares the fixnum path instruction and frame access counts with and
without failure links using the same register bank.

Ordered comparisons require REAL. On x86-64 both the library comparison
and a direct conditional branch recover the original operands on a type
failure. A split T2 entry can omit the frame store for a literal bound.
Its failure path reconstructs that bound from the instruction. The
branch target and failure link are distinct even when T2 inserts a
register shuffle along the taken edge. Equality and inequality require
NUMBER and compare both components when either argument is complex.

SVREF checks for a SIMPLE-VECTOR before checking the index. On x86-64
a failed index check reports the original index and (INTEGER 0 (n)),
where n is the exclusive upper bound. A failed owner check reports the
owner and SIMPLE-VECTOR. T2 includes local unwind edges for every linked
guard so a handler sees assignments made while evaluating the arguments.
The valid path has no extra call or safepoint.

AREF, ROW-MAJOR-AREF and CHAR report ARRAY or STRING for a bad owner
on x86-64. Resolving displacement may replace both operands with the
backing vector and an adjusted index. On failure the compiler reloads
the original arguments from their frame homes. The index bound is the
original array's total size, independent of its fill pointer.

SCHAR requires a SIMPLE-STRING and bypasses displacement resolution.
Indexed SETF validates the owner, index and element before mutating
storage. A failed store passes all three original arguments to Lisp.
For a valid owner and in-range index the condition reports the rejected
value and the array element type. Read and write failures can call the
same helper with different argument counts, so their dispatch stubs are
keyed by both the link and the count.

## Restart support in the compiler preview

The [restart regression](../../tests/preview/restarts.lisp) runs in T1 and
allocated T2. RESTART-BIND pushes a dynamically bound list of objects.
Each object holds a name, action, test, report and interactive function.
WITH-CONDITION-RESTARTS adds associations in a separate dynamic scope.
Search visits clusters from inner to outer in binding order. An
object selected with a condition-specific test can be invoked by identity
while active. Invoking it after scope exit signals CONTROL-ERROR.

RESTART-CASE saves the selected clause and its arguments, exits the
binding through RETURN-FROM and applies the clause after cleanup.
Direct ERROR and SIGNAL expressions associate the condition with that
cluster. The test re-signals from a nested handler and allocates five
large vectors while holding the selected restart.

Unhandled ERROR and explicit INVOKE-DEBUGGER call the dynamically bound
`*DEBUGGER-HOOK*` with the condition and the hook itself. Its binding is
NIL during the call so an error in the hook reaches the batch debugger
without recursively invoking the same hook. Active restarts remain
available until the hook transfers control or returns. On return the
batch debugger reports the original condition. BREAK suppresses the
hook. The [core test](../../tests/selfhost/core.py) resumes CERROR through
CONTINUE in a fresh process and checks that the hook binding unwinds.

CHECK-TYPE binds the arguments of a simple accessor place once. On
failure STORE-VALUE supplies a replacement, the setter stores it and
the getter reads back the value for a fresh check. The test corrects a
SECOND place twice. EGCL evaluates its list argument once, SBCL five
times. Both store 42. ASSERT supports retry via CONTINUE without an
interactive place list. Both passing paths skip restart construction.

WARN associates MUFFLE-WARNING while signalling. On normal return the
Lisp report goes to the preview's stderr sink. The cross-compiler can
report a simple target warning through the host SIMPLE-WARNING protocol.
It does not yet mirror arbitrary target subclasses. A dynamically
rebindable *ERROR-OUTPUT* still needs general stream support.

Standard runtime error integration, compound handler types, interactive
ASSERT places, arbitrary SETF expanders for CHECK-TYPE, restart report
printing and the interactive debugger remain under eg2-2ec.8.
