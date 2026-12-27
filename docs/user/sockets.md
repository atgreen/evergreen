# TCP and UDP sockets

EGCL includes `EGCL-SOCKETS` for TCP, UDP, and host name lookup. The examples
below use loopback addresses, so the server is reachable only from the same
machine.

## Exchange a line over TCP

This starts a server on an OS-assigned port, connects a client, and returns
the uppercased line:

```lisp
(let* ((listener (egcl-sockets:socket-listen "127.0.0.1" 0))
       (port (nth-value 1 (egcl-sockets:socket-local-name listener)))
       (server
         (egcl-thread:make-thread
          (lambda ()
            (let ((stream (egcl-sockets:socket-accept
                           listener :element-type 'character)))
              (unwind-protect
                   (write-line (string-upcase (read-line stream)) stream)
                (egcl-sockets:socket-close stream)))))))
  (unwind-protect
       (let ((client (egcl-sockets:socket-connect
                      "127.0.0.1" port :element-type 'character)))
         (unwind-protect
              (progn
                (write-line "hello" client)
                (finish-output client)
                (read-line client))
           (egcl-sockets:socket-close client)))
    (egcl-thread:join-thread server)
    (egcl-sockets:socket-close listener)))
;; => "HELLO"
```

Use `(unsigned-byte 8)` streams for binary protocols. Character streams use
UTF-8 and also support byte operations, which is useful for protocols with
text headers and binary bodies. `FINISH-OUTPUT` sends buffered output.

## Open a UDP socket

`UDP-OPEN` can bind a local address or connect to a peer. Send and receive
one datagram at a time:

```lisp
(let* ((receiver (egcl-sockets:udp-open
                  :local-host "127.0.0.1" :local-port 0))
       (port (nth-value 1 (egcl-sockets:socket-local-name receiver)))
       (sender (egcl-sockets:udp-open))
       (buffer (make-array 16 :element-type '(unsigned-byte 8))))
  (unwind-protect
       (progn
         (egcl-sockets:udp-send sender #(104 105)
                                :host "127.0.0.1" :port port)
         (multiple-value-list (egcl-sockets:udp-receive receiver buffer)))
    (egcl-sockets:socket-close sender)
    (egcl-sockets:socket-close receiver)))
;; => (2 #(127 0 0 1) PORT)
```

The first value from `UDP-RECEIVE` is the byte count, followed by the
sender address and port. UDP does not guarantee delivery or ordering.

## Timeouts and errors

Pass `:timeout` to `SOCKET-CONNECT`. For stream reads and writes, set
`:receive-timeout` or `:send-timeout` with `SOCKET-OPTION`; an expired stream
timeout signals `EGCL-SOCKETS:IO-TIMEOUT`. UDP receive timeouts and other OS
failures signal `SOCKET-OS-ERROR`. Use `SOCKET-OS-ERROR-KIND` to check portable
kinds such as `:connection-refused`, `:address-in-use`, and `:timeout` instead
of matching operating-system error numbers.

TCP, UDP, and name lookup are supported on Linux and Windows. Fiber socket
operations can park while waiting on Linux and Windows; on other targets they
wait like thread operations. Unix-domain sockets are not supported.

See the [EGCL-SOCKETS implementation reference](../developer/sockets.md) for
all options, return values, and target-specific behavior.
