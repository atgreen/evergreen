;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Diagnostic: the echo check from tests/sockets/fibers.py, alone, with
;;; progress lines, for a hang on macOS.
(defun listener () (egcl-sockets:socket-listen "127.0.0.1" 0 :backlog 128))
(defun port (l) (nth-value 1 (egcl-sockets:socket-local-name l)))
;; 64 echo connections on 4 carriers: server fibers wait together on one
;; listener, every exchange parks, and a garbage fiber forces collections
;; while they are parked.
(defvar *echo* (listener))
(defvar *n* 64)
(defvar *rounds* 40)
(defun server ()
  (let ((s (egcl-sockets:socket-accept *echo* :element-type 'character)))
    (unwind-protect
         (loop for line = (read-line s nil) while line
               do (write-line line s) (finish-output s))
      (close s))))
(defun client (i)
  (let ((s (egcl-sockets:socket-connect "127.0.0.1" (port *echo*) :element-type 'character)))
    (unwind-protect
         (loop for r below *rounds*
               always (let ((text (format nil "~D-~D-~A" i r (make-string (mod (* i r) 200) :initial-element #\x))))
                        (write-line text s) (finish-output s)
                        (equal (read-line s) text)))
      (close s))))
(defvar *clients-done* 0)
(print (let* ((servers (loop repeat *n* collect (egcl-fiber:make-fiber #'server)))
              (clients (loop for i below *n*
                             collect (let ((i i)) (egcl-fiber:make-fiber
                                                   (lambda () (prog1 (client i) (incf *clients-done*) (format t "client ~D done (~D)~%" i *clients-done*) (finish-output)))))))
              (garbage (egcl-fiber:make-fiber
                        (lambda () (loop while (< *clients-done* *n*)
                                         do (make-list 20000) (egcl-fiber:fiber-sleep 0.005))
                          :garbage)))
              (results (egcl-fiber:run-fibers (append servers clients (list garbage)) :carrier-count 4)))
         (count t (subseq results *n* (* 2 *n*)))))
(egcl-sockets:socket-close *echo*)
(format t "~&echo done~%")
