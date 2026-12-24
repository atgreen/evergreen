# egcl-embed-asdf

Use `:embedded-file` and `:embedded-tree` to include build-time assets in a
saved EGCL image or executable. ASDF loads the files into the running Lisp
before you call `egcl-ext:save-lisp-and-die`. The application can then open
the same paths on a machine without the original files.

The Linux `egcl` packages install this extension under
`/usr/share/common-lisp/source/egcl-embed/`. From a source checkout, run
this once in your build session before loading the application system:

```lisp
(asdf:load-asd (truename "lib/egcl-embed/egcl-embed-asdf.asd"))
```

For example, put this in `my-app.asd` alongside `deploy/config.sexp` and
`my-app.lisp`:

```lisp
(asdf:defsystem "my-app"
  :defsystem-depends-on ("egcl-embed-asdf")
  :serial t
  :components
  ((:embedded-tree "zoneinfo"
     :path "/usr/share/zoneinfo/"
     :only ("UTC" "America/*" "Europe/*"))
   (:embedded-file "config"
     :source "deploy/config.sexp"
     :path "/etc/my-app/config.sexp")
   (:file "my-app")))
```

- `:path` is the absolute pathname the application will open.
- `:source` defaults to `:path`. Relative sources resolve against the
  containing system or module. A missing source fails the load.
- A tree preserves relative names under the destination. `:only` selects
  files matching any of the supplied relative pathname patterns. Omit it
  to include all files. Use `"**/*.lisp"` to match Lisp files at any depth.

The qualified names `"egcl-embed-asdf:embedded-file"` and
`"egcl-embed-asdf:embedded-tree"` also work. After loading the system,
inspect the paths with `(egcl-ext:embedded-files)`. Build in a fresh Lisp
process to avoid carrying assets from previous loads.

Embedded files are read-only and shadow disk files at the same path.
Lisp can use `open`, `probe-file`, `truename`, `file-write-date` and
`directory` to access them. Child processes and foreign code using the
operating system's file APIs need real files. Anyone with the executable
can read its embedded data. Keep secrets out of the source tree.

Run `python3 tests/asdf/embed.py` after `make build` to exercise a saved
application after its original files have been removed.
