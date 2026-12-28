# EGCL for WebAssembly (experimental)

Evergreen Common Lisp for web browsers and Node.

**In a browser.** Serve the `web` directory from any static web server that
uses HTTPS, or on your own machine:

    python3 -m http.server --directory web

Then open http://localhost:8000/. It needs Chrome 133 or Firefox 134, or
later. Opening `index.html` as a file does not work.

**In Node 24 or later.** `egcl` is not a native program. Run it with
`egcl.mjs`, which takes the usual options:

    node egcl.mjs egcl --load hello.lisp

Threads, sockets, child processes and calls to C are missing. See
https://github.com/atgreen/evergreen/blob/main/docs/user/browser.md for the
`EGCL-JS` package, which calls JavaScript.
