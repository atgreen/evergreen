# Child processes

`EGCL-EXT:LAUNCH-PROGRAM` starts a program without waiting for it. The
`EGCL-EXT:PROCESS-*` functions wait for it, read its status, signal it and
close its streams. UIOP's `LAUNCH-PROGRAM`, `WAIT-PROCESS`,
`PROCESS-ALIVE-P`, `TERMINATE-PROCESS`, `PROCESS-INFO-PID` and
`CLOSE-STREAMS` use them, and so does `UIOP:RUN-PROGRAM` for a list
command. A string command runs through the shell and
`EGCL-EXT:RUN-PROGRAM`. Both work on Linux and Windows.

`lisp/process.lisp` defines the Lisp half in the bundled REPL. The names
are homed in `EGCL-PROCESS` and imported into `EGCL-EXT`, as the socket
names are (see [sockets](sockets.md)). The runtime half is
`runtime/src/code/process.rs`, reached through
`EGCL-PRIM:FOREIGN-OPERATION 24`. Its operation codes are documented there.

```lisp
(let ((p (egcl-ext:launch-program '("sort") :input :stream :output :stream)))
  (write-line "b" (egcl-ext:process-input p))
  (write-line "a" (egcl-ext:process-input p))
  (close (egcl-ext:process-input p))
  (list (read-line (egcl-ext:process-output p))   ; "a"
        (egcl-ext:process-wait p)))               ; 0
```

| Function | Behavior |
|---|---|
| `LAUNCH-PROGRAM command &key input output error-output environment directory wait` | `COMMAND` is a list of a program and its arguments, or a string for the shell: `/bin/sh -c`, or on Windows `cmd.exe /d /s /c` with the string passed as typed. A program name without a slash is searched for in `PATH`. `INPUT`, `OUTPUT` and `ERROR-OUTPUT` are each `NIL` for the null device, `T`, `:INHERIT` or `:INTERACTIVE` for this process's own descriptor, `:STREAM` for a pipe, or a pathname. A pathname is read for input and appended to, and created if missing, for output. `ERROR-OUTPUT` may be `:OUTPUT` to share the output. `ENVIRONMENT` is a list of `"NAME=VALUE"` strings that replaces the inherited environment, as on SBCL. `DIRECTORY` is the child's working directory; the Lisp process's own directory does not change. `WAIT` true waits before returning. It returns a `PROCESS`. A program that cannot start signals a `FILE-ERROR`. |
| `PROCESS-INPUT`, `PROCESS-OUTPUT`, `PROCESS-ERROR-OUTPUT` | The stream for each `:STREAM` argument, or `NIL`. Each is a bivalent Gray stream: characters as UTF-8, where a malformed sequence reads as U+FFFD, and octets. Output is buffered; `FINISH-OUTPUT` or `CLOSE` sends it. Closing the input stream gives the child end of file. |
| `PROCESS-WAIT process` | Waits for the process to end. Returns the exit code, or 128 plus the signal that ended it, with the signal as a second value. |
| `PROCESS-EXIT-CODE process` | As `PROCESS-WAIT`, but `NIL` at once while the process runs. |
| `PROCESS-STATUS process` | `:RUNNING`, `:EXITED` and the exit code, or `:SIGNALED` and the signal. |
| `PROCESS-ALIVE-P process` | True while the process runs. |
| `PROCESS-KILL process &optional (signal 15)` | Sends the signal unless the process has ended. |
| `PROCESS-PID process`, `PROCESS-CLOSE process` | The process ID; close every stream of the process. |

A pipe is a handle in the runtime's socket table, so reads, waits and
close work as for a socket connection. While other threads run, a
blocking read first waits for readiness at the thread's next park, and a
blocking `PROCESS-WAIT` runs there too, so collections need not wait.
Starting a process needs the subprocess permission, which the CLI grants.

On Windows:

- The shell is `%ComSpec%`, normally `cmd.exe`. `/d` skips AutoRun
  commands, and `/s` lets cmd parse the string exactly as typed, quotes
  and `^` escapes included. A list command's arguments are quoted for the
  usual Windows command-line parser.
- `PROCESS-KILL` ends the process with `TerminateProcess`, whatever the
  signal; signal 0 only checks that it runs. Its status then reports that
  signal, so `PROCESS-WAIT` answers 128 plus the signal and the signal, as
  on Unix.
- Exit codes are 32-bit, so a status above 255, such as `#xC0000005` for
  an access violation, is an exit code and not a signal.
- Programs end lines with CR LF; `READ-LINE` keeps the CR.
- A fiber reading or writing a pipe parks while the runtime's blocking
  pool makes the call, and `PROCESS-WAIT` parks on the process handle;
  see [sockets](sockets.md#windows).

Not supported: Lisp streams other than files as `INPUT` or `OUTPUT` (UIOP
signals a parameter error; `UIOP:RUN-PROGRAM` copies through a pipe or a
temporary file instead), pseudo-terminals and process groups. Run
`tests/ports/run.sh` for `tests/ports/process.lisp` and
`tests/library/run.sh tests/library/launch-program.lisp` to compare UIOP
with SBCL; the Windows workflow runs `tests/windows/process.lisp`.
