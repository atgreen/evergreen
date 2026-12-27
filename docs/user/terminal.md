# Terminal input and display

`EGCL-TERMINAL` provides raw keyboard input, terminal size, and display-width
helpers for programs that need a prompt, line editor, or full-screen view.
The terminal interface uses Unix terminal controls. Windows consoles, mouse
reports, and the kitty keyboard protocol are not supported.

## Read keys in raw mode

Use `WITH-RAW-MODE` so the terminal settings are restored when the body exits.
`READ-KEY` returns a key and a list of modifiers. It returns `NIL` when the
timeout expires and `:RESIZE` when the terminal window changes size.

```lisp
(egcl-terminal:with-raw-mode ()
  (loop
    (multiple-value-bind (key modifiers)
        (egcl-terminal:read-key :timeout 1)
      (cond
        ((null key) (write-line "waiting..."))
        ((eq key :resize)
         (multiple-value-bind (rows columns) (egcl-terminal:terminal-size)
           (format t "size: ~D x ~D~%" rows columns)))
        ((eql key #\q) (return))
        (t (format t "~S ~S~%" key modifiers))))))
```

Text and control keys are characters. Common navigation keys are keywords
such as `:UP`, `:DOWN`, `:LEFT`, `:RIGHT`, `:HOME`, and `:END`. Function keys
are `:F1` through `:F12`. A lone Escape is returned as `:ESCAPE` after a
short delay so it can be distinguished from an Escape sequence.

`READ-KEY` reads directly from the file descriptor and maintains its own
input buffer. Do not mix it with `READ-LINE` on the same terminal, because
standard input may already have buffered bytes.

## Terminal size and display width

`TERMINAL-SIZE` returns the row and column counts, or two `NIL` values when
the size is unknown. `STRING-DISPLAY-WIDTH` estimates columns for a string:

```lisp
(egcl-terminal:terminal-size)
(egcl-terminal:string-display-width "日本") ; => 4
```

The width calculation handles combining marks and East Asian wide characters,
but it does not measure grapheme clusters such as joined emoji.
