;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(load "languages/core.lisp")
(load "languages/clojure/reader.lisp")
(load "languages/clojure/vector.lisp")
(load "languages/clojure/list.lisp")
(load "languages/clojure/map.lisp")
(load "languages/clojure/lazy.lisp")
(load "languages/clojure/sequence.lisp")
(load "languages/clojure/compiler.lisp")
(load "languages/clojure/syntax.lisp")
(load "languages/clojure/bindings.lisp")
(load "languages/clojure/vars.lisp")
(load "languages/clojure/concurrency.lisp")
(load "languages/clojure/transactions.lisp")
(load "languages/clojure/exceptions.lisp")
(load "languages/clojure/application.lisp")
(egcl-ext:save-lisp-and-die "target/release/egclj" :application t :executable t
                           :toplevel #'evergreen.clojure::start)
