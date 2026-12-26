# Compiler diagnostics

When EGCL compiles your code, it reports mistakes it can see without
running it. It does this for `COMPILE`, `COMPILE-FILE`,
`WITH-COMPILATION-UNIT`, ASDF builds and each form typed at the REPL.

```text
; in DEFUN TOO-MANY, bad.lisp line 8, column 20:
;   8 | (defun too-many () (cons 1 2 3))
;     |                    ^
; caught WARNING:
;   CONS is called with 3 arguments, but it takes exactly 2 arguments.
```

Each report names the definition it is in and, for a file, the line and
column of the code, with that line and a caret under it. Every line
starts with `;`, so the output reads as Lisp comments, as SBCL's does.
At the end of a compilation unit with reports, a summary lists the
undefined functions and variables and the number of each kind of
warning.

## What is reported

| Mistake | Class | Kind |
|---|---|---|
| A call with a number of arguments the function cannot take | `ARGUMENT-COUNT-WARNING` | `WARNING` |
| A variable never defined, used as a global | `UNDEFINED-VARIABLE-WARNING` | `WARNING` |
| A call to a function the unit and the image do not define | `UNDEFINED-FUNCTION-WARNING` | `STYLE-WARNING` |
| A variable that is never read, or only assigned | `UNUSED-VARIABLE-WARNING` | `STYLE-WARNING` |
| A variable declared `IGNORE` that is used | `IGNORED-VARIABLE-WARNING` | `STYLE-WARNING` |

The classes are in `EGCL-EXT`. Each is a `SIMPLE-WARNING` or a
`SIMPLE-CONDITION` and `STYLE-WARNING`, through
`EGCL-EXT:COMPILER-WARNING` or `EGCL-EXT:COMPILER-STYLE-WARNING`. The
kinds follow [CLHS 3.2.5](https://www.lispworks.com/documentation/HyperSpec/Body/03_be.htm):
a `WARNING` is code that will fail when it runs, and a `STYLE-WARNING` is
code that is probably not what you meant. `COMPILE-FILE` returns true
for *warnings-p* for either, and for *failure-p* only for a `WARNING`.

- **Argument counts** are checked for the standard functions, against the
  lambda lists the standard gives them, for functions defined earlier in
  the same compilation unit, and for other functions in the image that
  have a recorded lambda list. A note shows the function's lambda list
  when it has one.
- **Undefined functions** are reported at the end of the compilation unit,
  so a call to a function defined later in the same file, or in a later
  file of the same ASDF build, is not reported. Functions that
  `DEFSTRUCT`, `DEFCLASS`, `DEFINE-CONDITION` and `DEFGENERIC` define
  count. A note names a defined function one letter away, or two for a
  name of more than five letters, as a hint for a misspelling.
- **Unused variables** are reported for the bindings you write: lambda
  lists, `LET` and `LET*`, `FLET` and `LABELS` functions,
  `MULTIPLE-VALUE-BIND` and `DESTRUCTURING-BIND`. A `DOTIMES`, `DOLIST` or
  `LOOP` variable that the body ignores is not reported, as in SBCL, nor
  is a method's parameter, which may be there only to match its generic
  function. Declare a variable `IGNORE` or `IGNORABLE` to say that it is
  unused on purpose.

EGCL reports only code you wrote. A call or binding inside a macro's
expansion, which you did not write, is the macro's business.

## Handling diagnostics

Each report is signaled as a condition before it is printed, as `WARN`
does, so a handler can inspect or muffle it:

```lisp
(handler-bind ((egcl-ext:unused-variable-warning #'muffle-warning))
  (compile-file "draft.lisp"))
```

`EGCL-EXT:COMPILER-DIAGNOSTIC-NAME` returns the variable or function a
report concerns. `EGCL-EXT:COMPILER-DIAGNOSTIC-CONTEXT` returns a plist
of where it is: `:DEFINITION`, `:FILE`, `:LINE`, `:COLUMN`, `:TEXT` (the
source line), `:FORM` (when there is no file position) and `:NOTES`.
`PRINC` of a report gives its one-line message, which for undefined
variables and functions is SBCL's: `undefined function: FOO`.

## Limits

- Type conflicts, such as `(car 5)`, and unreachable code are not yet
  reported.
- `LOAD` of a source file reports undefined variables only, as before.
  Compile the file to see the rest.
- The checks run once per top-level form before it is compiled, which
  adds about a tenth to the time `COMPILE-FILE` takes.

The checks are in `compiler/bootstrap/diagnostics.lisp`, and the printing
in `%COMPILER-DIAGNOSTIC` in `lisp/packages.lisp`. `make
test-diagnostics` runs `tests/diagnostics/check.lisp`, which compiles a
file of mistakes and a file of correct code that must produce no
reports.
