;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(import (scheme base) (scheme write) (evergreen diagnostics))
(define (sum n acc) (if (< n 0) acc (sum (- n 1) (+ n acc))))
(write (procedure-tier sum))
(newline)
(write (sum 1000000 0))
(newline)
(write (procedure-tier sum))
(newline)
