;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(defun await-dump (needle)
  (loop repeat 100
        for text = (egcl-ext:dump-threads nil)
        when (search needle text) return text
        do (sleep 0.005)
        finally (error "Expected ~A in ~A" needle text)))

;; Make both owners wait for the other's mutex. Unwind one owner to
;; release the other without relying on the test harness timeout.
(let ((a (egcl-thread:make-mutex)) (b (egcl-thread:make-mutex))
      (ready (vector nil nil)))
  (flet ((worker (i x y)
           (egcl-thread:make-thread
            (lambda ()
              (egcl-thread:with-mutex (x)
                (setf (svref ready i) t)
                (loop until (svref ready (- 1 i)) do (sleep 0.001))
                (egcl-thread:with-mutex (y) :done))))))
    (let ((one (worker 0 a b)) (two (worker 1 b a)))
      (unwind-protect
           (progn
             (await-dump "Probable wait cycle")
             (egcl-ext:gc :full t)
             (let ((s (await-dump "Probable wait cycle")))
               (assert (search "observed-owner=#" s))
               (assert (search "elapsed-us=" s))
               (assert (search "timeout=no" s))))
        (egcl-thread:terminate-thread one)
        (egcl-thread:join-thread one :default nil)
        (egcl-thread:join-thread two)))))

;; A timed acquisition under a recursive lock, with a second thread
;; joining the contender. Neither recursion nor a timeout implies a cycle.
(let ((m (egcl-thread:make-mutex :recursive t)) waiter joiner)
  (egcl-thread:with-mutex (m)
    (egcl-thread:with-mutex (m)
      (setf waiter (egcl-thread:make-thread
                    (lambda ()
                      (when (egcl-thread:grab-mutex m :timeout 3)
                        (egcl-thread:release-mutex m) :ok))))
      (setf joiner (egcl-thread:make-thread (lambda () (egcl-thread:join-thread waiter))))
      (let ((s (await-dump "wait=join")))
        (assert (search "wait=mutex" s))
        (assert (search "timeout=yes" s))
        (assert (search "target=#" s))
        (assert (not (search "Probable" s))))))
  (assert (eq :ok (egcl-thread:join-thread joiner))))

(let* ((m (egcl-thread:make-mutex)) (cv (egcl-thread:make-condition-variable))
       (worker (egcl-thread:make-thread
                (lambda ()
                  (egcl-thread:with-mutex (m)
                    (egcl-thread:condition-wait cv m :timeout 5))))))
  (let ((s (await-dump "wait=condition")))
    (assert (not (search "Probable" s))))
  (egcl-thread:with-mutex (m) (egcl-thread:condition-notify cv))
  (assert (egcl-thread:join-thread worker)))
(write-line "wait chains passed")
