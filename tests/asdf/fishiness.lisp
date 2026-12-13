;;; Compile in the same unit as the supplied UIOP macros.
(in-package :cl-user)

(defmacro host-fishy ()
  (list 'quote (uiop/package::record-fishy :host)))

(defun check-fishy ()
  (values (host-fishy)
          uiop/package::*all-package-fishiness*
          (uiop/package::note-package-fishiness :native 42)
          (let ((uiop/package::*all-package-fishiness* nil))
            (uiop/package::note-package-fishiness (error "suppressed")))
          uiop/package::*all-package-fishiness*
          uiop/package::*all-package-happiness*))
