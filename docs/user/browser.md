# Running EGCL in a browser

EGCL has an experimental WebAssembly port. It runs the same compiler, REPL
and libraries as the native builds, in a web page or in Node. Compiled Lisp
is WebAssembly code. Nothing is interpreted.

It needs a browser with 64-bit WebAssembly memory: Chrome 133 or Firefox 134,
or later. Safari needs version 27.3 or later, and nobody has tested it. Under
Node you need version 24 or later.

## Try it

The newest release runs at <https://atgreen.github.io/evergreen/repl/>.
Evergreen Scheme is at <https://atgreen.github.io/evergreen/repl/scheme/> and
the Clojure preview at <https://atgreen.github.io/evergreen/repl/clojure/>.

Each page is a terminal with a line editor for Lisp:

| Key | Does |
|---|---|
| Enter | Runs a complete form. In an unfinished one, starts a new indented line. |
| Alt-Enter, Shift-Enter | Starts a new line in any case. |
| Ctrl-Enter | Sends the entry as it is, for input that is not Lisp. |
| Tab | Indents the current line. |
| Up, Down | Move through the lines of an entry, and then through earlier entries. |
| Ctrl-R | Searches earlier entries. Ctrl-R again looks further back, Ctrl-G gives up. |
| Ctrl-A, Ctrl-E, Ctrl-K, Ctrl-U, Ctrl-W, Ctrl-Y, Alt-B, Alt-F | Move and delete as in a shell. |
| Ctrl-C | Interrupts running code, or drops the entry. With text selected, copies it. |

The bracket that matches the one at the cursor is highlighted. Earlier
entries are kept by the browser, up to 500 for each language. Keys typed
while code runs are not kept. The terminal is
[xterm.js](https://xtermjs.org/), whose licence is in `XTERM-LICENSE.txt`
beside the page.

It also runs with [ICL](https://github.com/atgreen/icl)'s interface at
<https://atgreen.github.io/evergreen/icl/>: an editor with highlighting and
completion, a package browser, an inspector, class graphs and notebooks. Type
`,help` for its commands. It downloads about 35 MB. ICL usually runs your code
in another process. Here both are one image, so its packages are among yours,
and what needs another process is missing: the profiler, coverage, `,sql`, the
AI commands and the interactive debugger. ICL's files are in `packaging/icl`.

ICL's notebooks work there too. Enter `,notebook`, then use *Upload…* or drop a
CSV file on the notebook. It opens as a notebook that reads the file into a
[Lisp-Stat](https://lisp-stat.dev/) data frame and shows a table and a chart.
Lisp-Stat is part of the page, without its sample data. Notebooks save
themselves with their results. They and all other files outside `/tmp` stay in
this browser, so clearing the site's data deletes them. `,notebook URL` opens a
notebook or data file from another site only if that site allows it (CORS).

## Download it

From version 0.4.0, each [release](https://github.com/atgreen/evergreen/releases)
has an `egcl-wasm64` archive with the page and the program for Node. Its
README says how to run them. To build them yourself, read on.

## Build and serve the page

The [target guide](../developer/targets.md#webassembly-experimental) lists what
the build needs. This makes the page in `build/wasm64/web`:

```bash
runtime/wasm/build.sh
```

Copy that directory to any static web server that uses HTTPS. To try it on
your own machine, serve it on localhost:

```bash
python3 -m http.server --directory build/wasm64/web
```

The page keeps the files you write, except those under `/tmp`, in the
browser's storage for that site. Clearing the site's data deletes them.

## Run it in Node

```bash
node runtime/wasm/egcl.mjs target/wasm64-unknown-unknown/release/egcl --load hello.lisp
```

It takes the same options as the native `egcl`.

## Call JavaScript

The `EGCL-JS` package calls JavaScript and lets JavaScript call Lisp:

```lisp
(egcl-js:js-eval "[1, 2, 3].map(x => x * 2).join('-')")
;; => "2-4-6"

(let ((math (egcl-js:js-eval "Math")))
  (egcl-js:js-invoke math "max" 3 10 7))
;; => 10

(egcl-js:js-call (egcl-js:js-eval "(f) => f(20) + 1") (lambda (x) (* x 2)))
;; => 41
```

- `JS-EVAL` returns the value of a program.
- `JS-CALL` calls a function, `JS-INVOKE` a method, and `JS-NEW` a constructor.
- `JS-REF` reads a property. Use `SETF` to change it.
- `JS-TYPE` and `JS-STRING` give the type and the text of any value.
- `JS-OCTETS` copies an `ArrayBuffer`, or a view of one, to a Lisp vector.
- `JS-TYPED-ARRAY` copies a simple numeric Lisp vector, or part of one, to a new
  typed array. Use it for large vectors, such as vertex data.
- `JS-REPLACE` copies a typed array to a Lisp vector of the same element type.

Strings, numbers and byte vectors are copied. In arguments, `T` and `NIL` are
`true` and `false`, and `:NULL` and `:UNDEFINED` are the other two constants.
Results use the same mapping. Any other JavaScript value becomes a `JS-OBJECT`,
a reference that the collector releases. `JS-RELEASE` releases one sooner.

A Lisp function that you pass as an argument works only until that call
returns. If JavaScript keeps it for later, wrap it with `JS-FUNCTION` and hold
on to the result.

A JavaScript exception signals `JS-ERROR`. A Lisp error in a callback becomes
a JavaScript exception. A callback must return to its caller: `(exit)`, and a
`THROW` to a tag outside the callback, signal `CONTROL-ERROR`.

Lisp runs in a worker, which limits what JavaScript it can reach:

- The page's document is not available. Send messages to the page instead.
- A promise does not settle while Lisp is running or waiting for input.

## Threads and fibers

`EGCL-THREAD`, `EGCL-FIBER` and `EGCL-CONCURRENCY` work as on other targets,
except that threads take turns on one processor. They let several activities
overlap, but do not make a computation faster. A thread gives way when it
waits, sleeps or yields, and also after a few milliseconds of running.

- While Lisp waits for a line of input, or for JavaScript to return, no thread
  runs.
- A thread that waits inside a JavaScript callback, or inside a handler for an
  error that compiled code found, cannot go on until the threads that it lets
  run meanwhile give way.
- The profiler needs threads that run in parallel, and signals an error.

## What is missing

Sockets, child processes, the profiler and calls to C signal errors.

`DISASSEMBLE` lists the WebAssembly instructions of the body that calls
enter now, T1 or T2, one to a line and indented by block. A branch shows
the offset it goes to. `(disassemble 'add)` starts like this:

```
; COMMON-LISP-USER::ADD T1 wasm64 (562 bytes)
  +0008:  (local 12 i64)
  +000b:    local.get 0
  +000d:    i64.load offset=744 align=8
```
