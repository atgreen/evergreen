;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Feature conditionals nested in a skipped form (eg2-eac7): each one is
;;; still tested, so it consumes the objects it would consume when read,
;;; as in ACL2's hons-raw.lisp. Compared with SBCL.
(read-from-string "#+nope (m #-(or x y) #+z (b) #-(or x y) (c)) :next")
(read-from-string "#+nope (m #-x #+z (b) (c)) :next")
(read-from-string "#+nope (m #+(and) #+(or) a b) :next")
(read-from-string "(m #-(or x y) #+z (b) #-(or x y) (c))")
(read-from-string "(m #+(and) #+(or) a b)")
(let ((*read-suppress* t)) (values (read-from-string "(#-(or x y) #+z (b) #-(or x y) (c)) :after")))
(read-from-string "#-nope #+(or) (skipped) kept")
