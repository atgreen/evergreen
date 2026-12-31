;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(import (scheme base) (scheme write) (prefix (demo sum) d:))
(define (helper x) 'wrong-scope)
(define answer (d:double! 21))
(write (list (d:add 20 22) answer (d:state)))
(newline)
