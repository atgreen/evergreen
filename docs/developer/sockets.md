# Evergreen-compatible TCP sockets

Provide the `EGCL::%SOCKET-*` primitives, `EGCL-EXT:IO-TIMEOUT` and
`EGCL-EXT:SOCKET-OS-ERROR` from Evergreen c0926876 (docs/egcl-lisp-api.md,
"Socket server primitives"), so the pinned usocket fork's
`backend/egcl.lisp` loads unchanged. As in Evergreen, these are adapter
interfaces for usocket, not a portable sockets API.

The `EGCL-SOCKETS` package adds what a full usocket backend needs beyond
them: UDP, socket options, non-blocking accept, portable error kinds,
name lookups, and character and bivalent streams. See
[EGCL-SOCKETS](#egcl-sockets) below.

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
| Readiness | `%SOCKET-LISTENER-READY-P listener &optional timeout-ms` and `%SOCKET-WAIT-FOR-INPUT stream &optional timeout-ms` poll one descriptor. `%SOCKET-WAIT-FOR-ANY sockets &optional timeout-ms` takes a list of socket streams and listener handles and answers those that can be read or accepted from at once, waiting until at least one can. A negative timeout waits indefinitely and zero polls. The listener polls by default; the stream waits, as on Evergreen. Buffered input and end of file count as ready. `LISTEN` reads ready bytes into the buffer, so no data is lost. |
| Timeouts | `%SOCKET-READ-TIMEOUT stream &optional timeout-ms` reads or sets `SO_RCVTIMEO`. NIL clears it. A read that times out signals `IO-TIMEOUT`, a `STREAM-ERROR` and `SIMPLE-CONDITION`, and the stream stays usable. |
| Names | `%SOCKET-LOCAL-NAME`, `%SOCKET-PEER-NAME` and `%SOCKET-LISTENER-LOCAL-NAME` return `(octets port)`. The vector has 4 octets for IPv4 and 16 for IPv6. A closed listener answers NIL, as does `%SOCKET-LOCAL-PORT`. `%SOCKET-FD` returns the descriptor. |
| Errors | An OS failure signals `SOCKET-OS-ERROR`, a `FILE-ERROR` and `SIMPLE-CONDITION`. `SOCKET-OS-ERROR-ERRNO` returns its errno, or NIL for a host that did not resolve. `SOCKET-OS-ERROR-KIND` returns a portable keyword (see below). A closed handle fails with `EBADF`. |
| Element types | `EGCL-INTERNAL::%EXPAND-TYPE-SPEC` returns `(UNSIGNED-BYTE 8)` or `CHARACTER` for a type equivalent to one of them, such as `FLEXI-STREAMS:OCTET`. |
| Permission | The CLI enables networking with `Window::enable_network`. An embedder that does not enable it cannot open connections, listeners or datagram sockets, or look up names. |

Not supported: Unix-domain sockets, connect deadlines that span several
addresses, and sandbox policy. A blocking call holds its thread inside a
runtime helper, like a blocking file read. While other threads run, a
read, receive or accept first waits for readiness in 20 ms slices, so
`INTERRUPT-THREAD` wakes the waiting thread, runs the interrupt and then
resumes the wait.

### Fibers

On Linux and Windows, a fiber that reads, writes or accepts on a TCP socket parks
instead of blocking, so its carrier runs other fibers meanwhile. The
design follows OpenJDK's virtual threads (`NioSocketImpl` and `Poller`):

1. The fiber tries the transfer without waiting (`MSG_DONTWAIT`). The
   socket itself stays in blocking mode, so threads that share it are
   unaffected.
2. If the transfer would block, the fiber registers the descriptor with
   a poller and parks. The poller is two Rust threads, one for reads and
   one for writes, each waiting in `epoll_wait` on one-shot
   registrations. It never touches the Lisp heap.
3. When the descriptor is ready, the poller wakes the fiber through its
   carrier's queue. The fiber removes its registration and tries again.
   A partial write keeps its place.

The socket's receive and send timeouts become the park's deadline, and
an expired one signals `IO-TIMEOUT` as it does for a thread.
`CANCEL-FIBER` and `INTERRUPT-THREAD` wake a parked fiber. Closing a
socket wakes the fibers waiting on it, and their operations then fail
as for a thread. `WAIT-FOR-INPUT`, `%SOCKET-LISTENER-READY-P`,
`UDP-RECEIVE` and reads from a child process's output pipe wait for
readiness on the poller in the same way, then read.

`SOCKET-CONNECT` and `RESOLVE-HOST` park too. A name lookup has no
nonblocking form, so it runs on a pool of up to 16 runtime worker
threads while the caller parks; a numeric address needs no worker. The
connect itself is nonblocking: the caller parks until the socket is
writable, reads its result and tries the next address on failure, with
the timeout applying to each address as before. OpenJDK does the lookup
part with its `Blocker`, which adds a carrier instead of using a pool.

The name lookups inside `SOCKET-LISTEN`, the UDP functions and
`REVERSE-LOOKUP` use the same pool: the runtime answers that the lookup
is pending, the caller parks, and the operation is repeated to collect
it. Writes to a child's input pipe park until the pipe is writable, and
each write is at most `PIPE_BUF` octets, which cannot block.
`PROCESS-WAIT` parks on the child's pidfd until it exits.

`%SOCKET-WAIT-FOR-ANY` parks once on all of its sockets: it registers
each with the poller and is woken by whichever becomes ready first,
instead of polling them in turn. Buffered input, end of file and a
closed socket count as ready.

Other targets have no poller, so fibers there wait as threads do.
`tests/sockets/fibers.py` and `tests/sockets/fiber-races.py` check these
paths on Linux and Windows.

On Windows the poller follows OpenJDK's `WEPollPoller` and the wepoll
library under it (`runtime/src/code/netpoll/windows.rs`). The AFD driver
behind Winsock answers `IOCTL_AFD_POLL`, a one-shot readiness poll that
completes through an I/O completion port, and one thread waits on that
port. As in wepoll, a socket has at most one poll outstanding, asking for
the union of what its readers and writers wait for; a waiter that needs
more cancels it and the poller resubmits. OpenJDK instead does not poll
for writes on Windows and retries them after a sleep. The kernel writes
into a small poll block, which lives until its completion arrives even
after a cancel; nothing on the Lisp heap goes to the kernel. Closing a
socket wakes its waiters directly, since shutting a listener down does
not complete its poll.

### Windows

The same interface runs on Winsock 2. The system calls are in
`runtime/src/code/sockets/windows.rs`, and the Linux ones in
`sockets/unix.rs`. Winsock has no per-call `MSG_DONTWAIT`, and a socket's
mode is shared by every thread using it, so Windows sockets stay
nonblocking. A blocking read, write, accept or datagram receive tries the
call, then waits for readiness with `WSAPoll` in 20 ms slices, up to the
socket's own timeout. A close ends the wait, which shutting the socket
down does not reliably do there. Differences from Linux:

- errno values are Winsock's (`WSAECONNREFUSED` is 10061). The error
  kinds below are the same.
- `reuse-address` is ignored. Windows already rebinds a port with lingering
  connections, and its `SO_REUSEADDR` would let another socket take over
  the port.
- A new IPv6 socket accepts IPv4-mapped addresses, as on Linux, unless
  `:ipv6-only` asks otherwise.
- A datagram longer than the buffer fills it and the rest is dropped, and
  a connected datagram socket that learns of an ICMP port unreachable
  fails with kind `:connection-refused`, both as on Linux.
- A pipe to a child process ([processes](../user/processes.md)) has no
  readiness the poller can wait for and no overlapped I/O. A fiber's read
  or write of one runs on the blocking pool, in a buffer of the pool's
  own, while the fiber parks, as OpenJDK runs such a call under a
  `Blocker` (`runtime/src/code/sockets/pipes.rs`). Octets a cancelled
  reader's read brings in go to the next read, and a cancelled write still
  completes. A fiber waiting for a child process parks on its process
  handle through the Windows thread pool (`RegisterWaitForSingleObject`).

## EGCL-SOCKETS

These functions are exported from `EGCL-SOCKETS`. Timeouts are in
seconds, a real number, or NIL for none. A host is a name, a numeric
address string, or an octet vector of 4 (IPv4) or 16 (IPv6) elements.
A listener is the same integer handle as `%SOCKET-LISTEN` returns, and a
TCP connection is a `SOCKET-STREAM`, so the primitives above work on
both.

### TCP

| Function | Behaviour |
|---|---|
| `socket-connect host port &key timeout element-type nodelay` | A connected stream. `TIMEOUT` bounds the connect. `NODELAY` sets `TCP_NODELAY`. |
| `socket-listen host port &key (backlog 5) (reuse-address t) ipv6-only` | A listener handle. `IPV6-ONLY` sets `IPV6_V6ONLY` before an IPv6 listener binds, so `"::"` with `:ipv6-only nil` accepts IPv4 clients too. |
| `socket-accept listener &key (wait t) element-type` | The next connection. With `:wait nil`, it answers NIL at once when no connection is pending. The listener is non-blocking, so this cannot hang even when another thread takes the connection first. |
| `socket-close socket` | Close a stream, listener handle or datagram socket. Answer NIL. |
| `socket-local-name socket`, `socket-peer-name socket` | Two values: the address octets and the port. They accept a stream, listener handle or datagram socket. |

`ELEMENT-TYPE` is `(UNSIGNED-BYTE 8)` (the default) for an octet stream,
or `CHARACTER`, a subtype of it, or `:DEFAULT` for a
`CHARACTER-SOCKET-STREAM`. A character stream encodes and decodes UTF-8
and is bivalent: `READ-BYTE`, `WRITE-BYTE` and octet vectors work on it
too, sharing the same buffers, so a protocol can switch between text
headers and a binary body. Its `STREAM-ELEMENT-TYPE` is `CHARACTER`.
Malformed input reads as U+FFFD, as `EGCL-EXT:OCTETS-TO-STRING` decodes
it. `UNREAD-CHAR` steps back over the character's octets, so a following
`READ-BYTE` sees them again. The exception is a character whose octets
straddled a buffer refill: it is held aside for the next `READ-CHAR`, and
`READ-BYTE` does not see it.

### Options

`(socket-option socket option)` reads an option and
`(setf (socket-option socket option) value)` sets it. `SOCKET` is a
stream, a listener handle or a datagram socket.

| Option | Socket option | Value |
|---|---|---|
| `:tcp-nodelay` (or `:nodelay`) | `TCP_NODELAY` | boolean |
| `:keepalive` | `SO_KEEPALIVE` | boolean |
| `:reuse-address` | `SO_REUSEADDR` | boolean |
| `:broadcast` | `SO_BROADCAST` | boolean |
| `:receive-timeout` | `SO_RCVTIMEO` | seconds or NIL |
| `:send-timeout` | `SO_SNDTIMEO` | seconds or NIL |
| `:receive-buffer` | `SO_RCVBUF` | bytes |
| `:send-buffer` | `SO_SNDBUF` | bytes |
| `:ipv6-only` | `IPV6_V6ONLY` | boolean |

A timeout reads back as an exact rational, in microseconds' precision. A
read that times out signals `IO-TIMEOUT`; a write that times out signals
it too. The OS may round a buffer size (Linux doubles it). An option the
socket does not support, such as `:tcp-nodelay` on a datagram socket,
signals `SOCKET-OS-ERROR`. An unknown option signals `TYPE-ERROR`.

### UDP

| Function | Behaviour |
|---|---|
| `udp-open &key host port local-host local-port family ipv6-only` | A `DATAGRAM-SOCKET`. `FAMILY` is `:ipv4` or `:ipv6`, by default that of `HOST` or `LOCAL-HOST` (IPv4 when both are possible), else `:ipv4`. `LOCAL-HOST` or `LOCAL-PORT` binds it (the wildcard address by default). `HOST` and `PORT` connect it. |
| `udp-bind socket host port` | Bind. Answer the socket. |
| `udp-connect socket host port` | Connect. A connected socket sends to its peer by default and receives only from it. Answer the socket. |
| `udp-send socket octets &key start end host port` | Send one datagram to `HOST` and `PORT`, or to the connected peer when `HOST` is NIL. Answer the count sent. An IPv6 socket reaches an IPv4 host through its mapped address. |
| `udp-receive socket octets &key start end` | Receive one datagram into `OCTETS`. Answer three values: the count, the sender's address octets and its port. A longer datagram is truncated. A receive timeout signals `SOCKET-OS-ERROR` with kind `:timeout`. |

A connected socket also reports an ICMP refusal: the next receive fails
with kind `:connection-refused`.

### Names

| Function | Behaviour |
|---|---|
| `resolve-host host` | The addresses of `HOST` as a list of octet vectors, in resolver order, without duplicates. |
| `reverse-lookup address` | The host name for an address (octets or a numeric string). An address without a name fails with kind `:host-not-found`. |

### Error kinds

`(socket-os-error-kind condition)`, also exported from `EGCL-EXT`, maps a
`SOCKET-OS-ERROR` or `IO-TIMEOUT` to one keyword, and any other condition
to NIL. The runtime classifies errno with the target's own values, so the
keywords are portable where the errno numbers are not. The kinds, and
the errno values behind them on Linux, are:

| Kind | errno |
|---|---|
| `:interrupted` | `EINTR` |
| `:bad-file-descriptor` | `EBADF`, `ENOTSOCK`, and a closed handle |
| `:operation-not-permitted` | `EPERM`, `EACCES` |
| `:invalid-argument` | `EINVAL` |
| `:out-of-memory` | `ENOMEM` |
| `:no-buffers` | `ENOBUFS` |
| `:protocol-not-supported` | `EPROTONOSUPPORT`, `EPROTOTYPE`, `ENOPROTOOPT` |
| `:socket-type-not-supported` | `EAFNOSUPPORT`, `ESOCKTNOSUPPORT` |
| `:operation-not-supported` | `EOPNOTSUPP` |
| `:address-in-use` | `EADDRINUSE` |
| `:address-not-available` | `EADDRNOTAVAIL` |
| `:network-down` | `ENETDOWN` |
| `:network-unreachable` | `ENETUNREACH` |
| `:network-reset` | `ENETRESET` |
| `:connection-aborted` | `ECONNABORTED`, `EPIPE` |
| `:connection-reset` | `ECONNRESET` |
| `:already-shutdown` | `ESHUTDOWN` |
| `:timeout` | `ETIMEDOUT`, and an expired receive, send or connect timeout |
| `:would-block` | `EAGAIN` |
| `:connection-refused` | `ECONNREFUSED` |
| `:host-down` | `EHOSTDOWN` |
| `:host-unreachable` | `EHOSTUNREACH` |
| `:not-connected` | `ENOTCONN` |
| `:in-progress` | `EINPROGRESS`, `EALREADY` |
| `:host-not-found` | a name that did not resolve (`EAI_NONAME` and the like) |
| `:try-again` | `EAI_AGAIN` |
| `:no-recovery` | `EAI_FAIL` |
| `:other` | anything else |

The names and grouping follow Miser's `SOCKET-ERROR-KIND`, which follow
usocket's conditions.

## Mapping for the usocket backend

The pinned usocket fork (github.com/atgreen/usocket, `backend/egcl.lisp`)
lives outside this repository and is not changed here. The table gives
the change for each part of usocket that it refuses or leaves out today.
Miser's backend (`tests/bench/deps/usocket/miser.patch` in Miser) is the
model; its `MISER-SOCKET` calls map one to one.

| usocket | EGCL-SOCKETS |
|---|---|
| `socket-connect` `:protocol :stream`, any `:element-type` | `(socket-connect host port :timeout connection-timeout :element-type element-type :nodelay nodelay)`, then `(setf (socket-option s :receive-timeout) read-timeout)` |
| `socket-connect` `:protocol :datagram` | `(udp-open :host host :port port :local-host local-host :local-port local-port)` wrapped in `make-datagram-socket`, `:connected-p (and host port t)` |
| `socket-listen` with any `:element-type` | `(socket-listen host port :backlog backlog :reuse-address reuse)`. For the wildcard host, try `"::"` with `:ipv6-only nil` and fall back to `"0.0.0.0"` on `:socket-type-not-supported` or `:address-not-available`. |
| `socket-accept` with any `:element-type` | `(socket-accept listener :element-type element-type)` |
| `socket-send` on a datagram socket | `(udp-send s buffer :start offset :end (+ offset size) :host host :port port)` |
| `socket-receive` on a datagram socket | `(udp-receive s buffer :end length)`, returning `(values buffer count host port)` |
| `get-local-name`, `get-peer-name` on any socket | `socket-local-name`, `socket-peer-name` |
| `get-hosts-by-name` | `resolve-host` |
| `get-host-by-address` | `reverse-lookup` |
| `socket-option` `:receive-timeout`, `:send-timeout`, `:reuse-address`, `:broadcast`, `:tcp-nodelay`, `:keepalive` (option.lisp) | `socket-option` with the same keyword |
| `handle-condition` | `(case (socket-os-error-kind c) ...)` to usocket's conditions, as Miser's backend does: `:connection-refused` to `connection-refused-error`, `:address-in-use` to `address-in-use-error`, `:timeout` to `timeout-error`, `:host-not-found` to `ns-host-not-found-error`, `:try-again` to `ns-try-again-error`, and so on |
| `wait-for-input-internal` on a datagram socket | `%socket-wait-for-input` takes streams only; use `%socket-listener-ready-p` on `(datagram-socket-handle s)`, which polls any handle |

Run `make test-sockets` for the loopback checks in
`tests/sockets/sockets.py`. Set `EGCL` and `QEMU_LD_PREFIX` to run them
against a cross build.
