;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(load "languages/core.lisp")
(load "languages/python/lexer.lisp")
(load "languages/python/parser.lisp")
(load "languages/python/objects.lisp")
(load "languages/python/operators.lisp")
(load "languages/python/scope.lisp")
(load "languages/python/compiler.lisp")
(load "languages/python/runtime.lisp")
(load "languages/python/builtins.lisp")
(load "languages/python/library.lisp")
(load "languages/python/generators.lisp")
(load "languages/python/match.lisp")
(load "languages/python/stdlib.lisp")
(load "languages/python/posix.lisp")
(load "languages/python/sre.lisp")
(load "languages/python/codecs.lisp")
(load "languages/python/capi.lisp")
(load "languages/python/application.lisp")
;; Saved applications run loaded code in T1, and code promoted while
;; loading is saved as T1. Compile the runtime with T2 before saving,
;; as make release does for EGCL's own library.
(evergreen.python::embed-library "languages/python/lib/")
;; EGPY_DEBUG_BUILD=1 keeps the runtime in T1, whose frames have names
;; in the backtrace that EGPY_LISP_BACKTRACE prints.
(unless (egcl-ext:getenv "EGPY_DEBUG_BUILD")
  (evergreen.python::compile-runtime-t2))
(evergreen.python::initialize-python)
(egcl-ext:save-lisp-and-die "target/release/egpy" :application t :executable t
                           :toplevel #'evergreen.python::start)
