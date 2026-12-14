;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Compile a guarded inline candidate solely from native Arm observations.
(load "compiler.lisp")
(in-package #:egcl.xc)

(defun save-feedback (id selected)
  (with-open-file (out (format nil "~A/unit~D.s" (third sb-ext:*posix-argv*) id)
                       :direction :output :if-exists :supersede)
    (write-arm-unit (arm64-inline-job selected) out)))

(let* ((*read-eval* nil)
       (caller (profile-caller))
       (leaf (profile-leaf))
       (cfg (build-pruned-ssa caller 131 1)))
  (labels ((resolve (def rev)
             (when (= rev 1) (case def (131 caller) (33 leaf))))
           (next (old) (merge-profile-epoch old (list (read)) #'resolve))
           (job (snapshot) (profiled-inline-job cfg snapshot #'resolve :target :arm64)))
    (let* ((hot (next (make-profile-snapshot)))
           (selected (job hot))
           (changed (next hot)))
      (assert (equal '(131 33) (mapcar #'first (inline-job-path selected))))
      ;; Training observes both the increment and the result addition.
      (let ((sites (loop for (id op) in (selected-guards (inline-job-machine selected))
                         for frames = (gethash id (inline-job-sites selected))
                         do (assert (eq op :guard-add))
                         collect (mapcar #'inline-frame-site frames))))
        (assert (equal sites '((3 3) (3 5)))))
      ;; The next epoch spans six revisions. It cannot justify the old guard.
      (assert (eq :diffuse (getf (first (plan-profiled-calls cfg changed #'resolve)) :reason)))
      (assert (null (job changed)))
      (format t "AArch64 native feedback selected an inline path and declined after rebinding.~%")
      (save-feedback 132 selected))))

(dolist (packet '(nil t))
  (let* ((*read-eval* nil)
         (path (branching-path packet))
         (id (caar path))
         (cfg (build-pruned-ssa (second (first path)) id 1)))
    (flet ((resolve (def rev) (when (= rev 1) (second (assoc def path)))))
      (let* ((hot (merge-profile-epoch (make-profile-snapshot) (list (read)) #'resolve))
             (selected (profiled-inline-job cfg hot #'resolve :target :arm64)))
        (assert (equal (list id 340) (mapcar #'first (inline-job-path selected))))
        (assert (selected-guards (inline-job-machine selected)))
        ;; Check the caller and both child branches independently.
        (let* ((cfg (machine-function-cfg (inline-job-machine selected)))
               (sampled (loop for b in (cfg-blocks cfg)
                              when (some #'arc-samples (bb-outgoing b))
                                collect (instruction-op (car (last (bb-instructions b)))))))
          (assert (equal sampled '(:branch-nil :branch-eq :exit-ge))))
        (save-feedback (+ id 10) selected)))))
