;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(in-package #:egcl.xc)

(defun test-array-jobs (target save)
  ;; Overwrite the owner on success. The original must survive a miss.
  (let ((core (make-core-function :arity 2 :homes 2
                                  :operations '((1 :aref 0 0 1) (2 :return 0)))))
    (dolist (layout (array-layouts))
      (let ((id (+ 200 layout)))
        (flet ((job (count other)
                 (let* ((batch `(:egcl-profile 1
                                  (,id 1 1 ,egcl.abi::+profile-layout+ 10000 ,other
                                       (,(1+ layout) ,count))))
                        (snapshot (merge-profile-epoch (make-profile-snapshot) (list batch)
                                                       (constantly t))))
                   (build-profiled-machine core id 1 snapshot :target target))))
          (assert (null (selected-guards (job 255 0))))
          (assert (null (selected-guards (job 379 21))))
          (let ((machine (job 380 20)))
            (assert (equal '((1 :guard-aref)) (selected-guards machine)))
            (funcall save id core machine)))))))
