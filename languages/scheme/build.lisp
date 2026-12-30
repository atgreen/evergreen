;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(load "languages/core.lisp")
(load "languages/scheme/reader.lisp")
(load "languages/scheme/compiler.lisp")
(load "languages/scheme/rules.lisp")
(load "languages/scheme/definitions.lisp")
(load "languages/scheme/promises.lisp")
(load "languages/scheme/parameters.lisp")
(load "languages/scheme/quasiquote.lisp")
(load "languages/scheme/expand.lisp")
(load "languages/scheme/sequences.lisp")
(load "languages/scheme/text.lisp")
(load "languages/scheme/system.lisp")
(load "languages/scheme/ports.lisp")
(load "languages/scheme/application.lisp")
(evergreen.scheme::load-standard-syntax "languages/scheme/derived.scm")
(egcl-ext:save-lisp-and-die "target/release/egscm" :application t :executable t
                           :toplevel #'evergreen.scheme::start)
