# Evergreen-compatible TCP sockets

Provide the `EGCL::%SOCKET-*` primitives, `EGCL-EXT:IO-TIMEOUT` and
`EGCL-EXT:SOCKET-OS-ERROR` from Evergreen c0926876 (docs/egcl-lisp-api.md,
"Socket server primitives"), so the pinned usocket fork's
`backend/egcl.lisp` loads unchanged. As in Evergreen, these are adapter
interfaces for usocket, not a portable sockets API.

## Status

`lisp/sockets.lisp` defines them in the bundled REPL. The runtime half is
`runtime/src/code/sockets.rs`, reached through `EGCL-PRIM:SOCKET-OPERATION`
(runtime mode 36). Its operation codes are documented there.

The compiler gives functions named in `EGCL` and `EGCL-EXT` fixed library
entries. These names are therefore homed in `EGCL-SOCKETS` and imported
into `EGCL` and `EGCL-EXT`. Reading `egcl::%socket-connect` or
`egcl-ext:io-timeout` gives the same symbol as Evergreen. The printer shows
the `EGCL-SOCKETS` home.

| Area | State |
|---|---|
| Connections | `%SOCKET-CONNECT host port &optional timeout-ms` resolves the host and tries each address in turn. It returns a bidirectional `(UNSIGNED-BYTE 8)` Gray stream with 8 KiB input and output buffers. `FORCE-OUTPUT` or `FINISH-OUTPUT` sends the buffered output. `CLOSE` flushes it unless `:ABORT` is true. |
| Listeners | `%SOCKET-LISTEN &optional host port backlog reuse-address` returns an integer handle. The defaults are `"127.0.0.1"`, port 0, a backlog of 5 and `SO_REUSEADDR`. `%SOCKET-ACCEPT` blocks. `%SOCKET-CLOSE` shuts the listener down, which wakes a thread blocked in accept. |
| Readiness | `%SOCKET-LISTENER-READY-P listener &optional timeout-ms` and `%SOCKET-WAIT-FOR-INPUT stream &optional timeout-ms` poll one descriptor. A negative timeout waits indefinitely and zero polls. The listener polls by default; the stream waits, as on Evergreen. Buffered input and end of file count as ready. `LISTEN` reads ready bytes into the buffer, so no data is lost. |
| Timeouts | `%SOCKET-READ-TIMEOUT stream &optional timeout-ms` reads or sets `SO_RCVTIMEO`. NIL clears it. A read that times out signals `IO-TIMEOUT`, a `STREAM-ERROR` and `SIMPLE-CONDITION`, and the stream stays usable. |
| Names | `%SOCKET-LOCAL-NAME`, `%SOCKET-PEER-NAME` and `%SOCKET-LISTENER-LOCAL-NAME` return `(octets port)`. The vector has 4 octets for IPv4 and 16 for IPv6. A closed listener answers NIL, as does `%SOCKET-LOCAL-PORT`. `%SOCKET-FD` returns the descriptor. |
| Errors | An OS failure signals `SOCKET-OS-ERROR`, a `FILE-ERROR` and `SIMPLE-CONDITION`. `SOCKET-OS-ERROR-ERRNO` returns its errno, or NIL for a host that did not resolve, so usocket maps `ECONNREFUSED`, `EADDRINUSE` and the others to its own conditions. A closed handle fails with `EBADF`. |
| Element types | `EGCL-INTERNAL::%EXPAND-TYPE-SPEC` returns `(UNSIGNED-BYTE 8)` or `CHARACTER` for a type equivalent to one of them, such as `FLEXI-STREAMS:OCTET`. |
| Permission | The CLI enables networking with `Window::enable_network`. An embedder that does not enable it cannot open connections or listeners. |

Not supported: UDP, Unix-domain sockets, character socket streams (usocket
refuses them, as on Evergreen), cooperative fiber waits, and sandbox
policy. A blocking call holds its thread inside a runtime helper, like a
blocking file read. While other threads run, a read or accept first waits
for readiness in 20 ms slices, so `INTERRUPT-THREAD` wakes the waiting
thread, runs the interrupt and then resumes the wait.

Run `make test-sockets` for the loopback checks in
`tests/sockets/sockets.py`. Set `EGCL` and `QEMU_LD_PREFIX` to run them
against a cross build.
