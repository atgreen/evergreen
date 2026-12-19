# Terminal control

`EGCL-TERMINAL` gives programs the parts a line editor or a full-screen
program needs: raw mode, the window size, resize notification, keys with
escape sequences decoded, and display widths. It does not change the REPL's
own line reading.

```lisp
(egcl-terminal:with-raw-mode ()
  (loop
    (multiple-value-bind (key modifiers) (egcl-terminal:read-key :timeout 1)
      (case key
        ((nil) (format t "tick~%"))
        (:resize (format t "now ~A~%" (multiple-value-list (egcl-terminal:terminal-size))))
        (t (format t "~S ~S~%" key modifiers)
           (when (eql key #\q) (return)))))))
```

## Status

`lisp/terminal.lisp` defines the package in the bundled REPL. The runtime
half is `runtime/src/code/terminal.rs`, reached through
`EGCL-PRIM:FOREIGN-OPERATION 22`. Its operation codes are documented there.
The display-width tables are `lisp/width-table.lisp`, generated from the
Unicode 18.0.0 `UnicodeData.txt` and `EastAsianWidth.txt` by
`sbcl --script abi/width-table.lisp UnicodeData.txt EastAsianWidth.txt`.

| Area | State |
|---|---|
| Terminals | `TERMINAL-P &optional (fd 0)` is true when the descriptor is a terminal. |
| Size | `TERMINAL-SIZE &optional fd` returns `(values rows columns)` from `TIOCGWINSZ`, or `(values nil nil)`. Without a descriptor it asks standard output, then standard input. |
| Raw mode | `WITH-RAW-MODE ((&key (fd 0) (output-processing t)) &body body)` runs the body with the terminal in raw mode (`cfmakeraw`: no echo, no line editing, no signal keys, so Ctrl-C arrives as `(code-char 3)`). With `:OUTPUT-PROCESSING` true, the default, output still turns newline into CR LF, so `FORMAT`'s `~%` works. `ENABLE-RAW-MODE` and `DISABLE-RAW-MODE` are the unpaired forms, and `RAW-MODE-DEPTH` counts the levels. Raw mode is process-wide and nests: the first level saves the settings and the last restores them. `WITH-RAW-MODE` unwinds to the depth it saw on entry, so an interrupt that arrives as it enters cannot leave the terminal raw. Typeahead is kept. |
| Restoration | While raw mode is on, the runtime also restores the saved settings when the process exits, on a fatal signal whose action is the default (SIGHUP, SIGINT, SIGQUIT, SIGTERM, SIGABRT, SIGBUS, SIGILL), and on a fatal SIGSEGV. The signal still kills the process. A signal that already has a handler is left alone, and SIGKILL cannot be caught. |
| Resizes | From first use, a SIGWINCH handler sets a flag. Waits check it every 20 ms. `RESIZED-P` reads and clears it; `READ-OCTETS` and `READ-KEY` report it as `:RESIZE`. The handler uses `SA_RESTART`, so it does not interrupt other system calls. |
| Raw input | `READ-OCTETS buffer &key (fd 0) start end timeout` waits up to `TIMEOUT` seconds (NIL waits indefinitely, 0 polls) and reads what is ready. It returns `(values count status)`, with status `:DATA`, `:TIMEOUT`, `:RESIZE` or `:EOF`. A failure signals `TERMINAL-ERROR`, whose `TERMINAL-ERROR-ERRNO` is the errno. |
| Keys | `READ-KEY &key (fd 0) timeout escape-timeout` returns `(values key modifiers)`. A key is a character for text and control keys (UTF-8 is decoded, and a malformed sequence is U+FFFD; Enter is `#\Return` and Backspace is usually `#\Rubout`) or a keyword: `:UP :DOWN :LEFT :RIGHT :HOME :END :BEGIN :INSERT :DELETE :PAGE-UP :PAGE-DOWN :BACKTAB :F1`..`:F12 :ESCAPE :PASTE-START :PASTE-END` (bracketed paste) or `:UNKNOWN`. It returns `:RESIZE`, `:EOF`, or NIL when the timeout expires. Modifiers are a list of `:SHIFT :ALT :CONTROL :META` from xterm's `CSI 1;m` parameters; ESC before a character is `:ALT`. A lone ESC is `:ESCAPE` when no more input follows within `*ESCAPE-TIMEOUT*` seconds (0.05). It understands the CSI and SS3 forms of xterm, VT220, rxvt and the Linux console. |
| Widths | `DISPLAY-WIDTH character` is 0 for controls, combining marks (Mn, Me), format characters (Cf, except SOFT HYPHEN), Hangul medial vowels and final consonants and ZERO WIDTH SPACE; 2 for East Asian Wide and Fullwidth characters, including unassigned CJK code points; and 1 otherwise. `STRING-DISPLAY-WIDTH string &key start end` adds them up. It does not model grapheme clusters, such as emoji joined with ZERO WIDTH JOINER. |
| Threads | While other threads run, a wait runs at the thread's next park, as socket waits do, so collections need not wait for it. It waits in 20 ms slices, so `INTERRUPT-THREAD` wakes a thread waiting in `READ-KEY` or `READ-OCTETS`. |

The reads use the descriptor directly. They do not see input that
`*STANDARD-INPUT*` has already buffered, so do not mix them with
`READ-LINE` on the same terminal. `READ-KEY` keeps its own small buffer of
octets that arrived together, shared by every thread; read keys from one
thread at a time.

Not supported: Windows consoles, terminfo (`READ-KEY` decodes the common
sequences directly), mouse reports and the kitty keyboard protocol.

Run `python3 tests/asdf/terminal.py` (part of `make test-asdf`) for the
checks on a pseudo-terminal.
