;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
(define-library (srfi 111)
  (import (scheme base))
  (export box box? unbox set-box!)
  (begin
    (define-record-type <box>
      (box item) box?
      (item unbox set-box!))))
