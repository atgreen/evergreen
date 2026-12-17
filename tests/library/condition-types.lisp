;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Every standard condition type can be made; an unknown type is a TYPE-ERROR.
(loop for tp in '(arithmetic-error cell-error condition control-error division-by-zero end-of-file error
                  file-error floating-point-inexact floating-point-invalid-operation floating-point-overflow
                  floating-point-underflow package-error parse-error print-not-readable program-error
                  reader-error serious-condition simple-condition simple-error simple-type-error
                  simple-warning storage-condition stream-error style-warning type-error unbound-slot
                  unbound-variable undefined-function warning)
      collect (typep (make-condition tp) tp))
(list (subtypep 'storage-condition 'serious-condition) (subtypep 'storage-condition 'error))
(handler-case (make-condition 'no-such-condition-type) (type-error (e) (type-error-datum e)))
