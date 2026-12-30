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
(load "languages/python/application.lisp")
(evergreen.python::initialize-python)
(egcl-ext:save-lisp-and-die "target/release/egpy" :application t :executable t
                           :toplevel #'evergreen.python::start)
