# Run and manage child processes

Use UIOP for most subprocess work. `UIOP:RUN-PROGRAM` runs a command and
waits for it; `UIOP:LAUNCH-PROGRAM` returns a process you can communicate with
or wait for.

## Run a command and capture output

Pass a list to run a program directly. Pass a string when you want the
platform shell to interpret it:

```lisp
(uiop:run-program '("echo" "hello") :output :string)
;; => "hello\n"

(uiop:run-program "printf 'a\\nb\\n' | wc -l" :output :string)
;; Runs through the shell.
```

When the command exits unsuccessfully, UIOP signals
`UIOP:SUBPROCESS-ERROR` by default. Read its exit code from the condition:

```lisp
(handler-case (uiop:run-program '("false"))
  (uiop:subprocess-error (condition)
    (uiop:subprocess-error-code condition)))
;; => 1
```

## Read and write a running process

Set `:INPUT` and `:OUTPUT` to `:STREAM` to get Lisp streams connected to the
child. Close the input stream when you are done writing so the child receives
end-of-file.

```lisp
(let ((process (uiop:launch-program '("sort")
                                    :input :stream :output :stream)))
  (write-line "b" (uiop:process-info-input process))
  (write-line "a" (uiop:process-info-input process))
  (close (uiop:process-info-input process))
  (list (read-line (uiop:process-info-output process))
        (uiop:wait-process process)))
;; => ("a" 0)
```

The process streams accept characters encoded as UTF-8 and octets. Output is
buffered; call `FINISH-OUTPUT` when the child needs data before the stream is
closed.

## Launch options and process status

`UIOP:LAUNCH-PROGRAM` accepts the stream, environment, and directory
options below. It returns a UIOP process-info object. The lower-level
`EGCL-EXT:LAUNCH-PROGRAM` accepts the same options and also has `:WAIT`; it
returns an EGCL process object.

| Option | Meaning |
|---|---|
| `:input`, `:output`, `:error-output` | `NIL` uses the null device; `T`, `:INHERIT`, or `:INTERACTIVE` inherits the corresponding parent stream; `:STREAM` creates a pipe; a pathname redirects to a file. Use `:OUTPUT` for `:ERROR-OUTPUT` to combine output streams. |
| `:environment` | A list of `"NAME=VALUE"` strings that replaces the child's inherited environment. |
| `:directory` | The child's working directory; it does not change the Lisp process's directory. |

The UIOP process-info object works with `UIOP:WAIT-PROCESS`,
`UIOP:PROCESS-ALIVE-P`, `UIOP:TERMINATE-PROCESS`, and
`UIOP:PROCESS-INFO-PID`. EGCL's `EGCL-EXT:LAUNCH-PROGRAM` returns a process
object with `PROCESS-STATUS`, `PROCESS-EXIT-CODE`, `PROCESS-KILL`, and
`PROCESS-CLOSE`. `PROCESS-EXIT-CODE` returns `NIL` while the child is still
running. `PROCESS-CLOSE` closes its streams; it does not terminate the child.

A command list starts the named program directly and searches `PATH` when the
program name has no slash. A command string runs through `/bin/sh` on Unix or
`cmd.exe` on Windows. Shell quoting and syntax therefore depend on the
platform. Windows exit codes are 32-bit, and Windows text streams keep the
carriage return in CR LF line endings.

EGCL supports Linux and Windows subprocesses. It does not provide
pseudo-terminals or process groups. UIOP redirection accepts files and the
stream modes above; arbitrary Lisp streams are not supported for child
input or output.
