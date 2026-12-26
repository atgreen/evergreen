;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Run the producer and consumer in separate processes. No host reader
;;; or source replay is used to recover the provider's declarations.
(load (second sb-ext:*posix-argv*))
(dolist (file '("core" "template" "bootstrap/world" "bootstrap/literals"
                "bootstrap/reader" "bootstrap/expand" "bootstrap/environment" "bootstrap/places"
                "bootstrap/cltl2" "bootstrap/structures" "bootstrap/metadata" "front"))
  (load (format nil "../../compiler/~A.lisp" file)))
(in-package #:egcl.xc)

;; A pathname is one graph node even when several constants refer to it.
;; Resolve it only once, after validating lengths and Unicode scalars.
(let* ((w (make-world)) (path (read-physical-path w "sandbox/λ.txt"))
       (bytes (encode-metadata w (vector path path)))
       (nodes (decode-metadata nil bytes))
       (reads 0))
  (setf (world-pathname-reader w)
        (lambda (text) (incf reads) (pathname text)))
  (let ((copy (materialize-literal w nodes t)))
    (assert (eq (aref copy 0) (aref copy 1)))
    (assert (equal path (aref copy 0)))
    (assert (= reads 1)))
  (let ((single (encode-metadata w path)))
    (assert (= 21 (aref single 8)))
    (assert (handler-case (progn (decode-metadata w (subseq single 0 (1- (length single)))) nil)
              (error () t)))
    (setf (aref single 13) 0 (aref single 14) #xd8)
    (assert (handler-case (progn (decode-metadata w single) nil) (error () t)))
    (assert (= reads 1))))

;; A file dictionary stores spellings, including wide names and ID zero.
;; A private input symbol in both graphs is one uninterned symbol across
;; the file's actions, as CLHS 3.2.4.4 requires of a compiled file
;; (GitHub #1832).
(let* ((w (make-world)) (ids (make-hash-table :test #'equal))
       (names (make-array 1 :adjustable t :fill-pointer 0))
       (high (metadata-high-bytes))
       (x (vector (target-symbol w "KEYWORD" "FIRST" t) (make-symbol "FIRST")
                  (target-symbol w "KEYWORD" "λ🌲" t)))
       (a (encode-metadata w x ids)) (b (encode-metadata w x ids)))
  (assert (< (length b) (length a)))
  (assert (= 3 (hash-table-count ids)))
  (assert (handler-case (progn (decode-metadata nil b) nil) (error () t)))
  (assert (handler-case (progn (decode-metadata nil b 0 (length b) high names) nil)
            (error () t)))
  (let* ((u (decode-metadata nil a 0 (length a) high names))
         (v (decode-metadata nil b 0 (length b) high names))
         (first (materialize-literal w u t)) (second (materialize-literal w v t)))
    (assert (= 3 (length names)))
    (dolist (i '(0 2))
      (assert (eq (aref x i) (aref first i))))
    (dotimes (i 3)
      (assert (eq (aref first i) (aref second i))))
    (assert (null (symbol-package (aref first 1))))
    (assert (equal "FIRST" (symbol-name (aref first 1))))))

;; The package and name use the same encoding. Do not intern a private
;; symbol or conflate two private names with the same spelling.
(let ((w (make-world)))
  (dolist (name '("" "aÿ" "λ" "X🌲"))
    (let* ((sym (make-symbol name))
           (bytes (encode-metadata w sym))
           (copy (decode-metadata w (encode-metadata w (vector sym sym (make-symbol name))))))
      (assert (= (if (member name '("" "aÿ") :test #'equal) 17 1) (aref bytes 8)))
      (assert (null (symbol-package (aref copy 0))))
      (assert (equal name (symbol-name (aref copy 0))))
      (assert (eq (aref copy 0) (aref copy 1)))
      (assert (not (eq (aref copy 0) (aref copy 2))))))
  (define-package w "Δ" :use '("CL"))
  (let* ((sym (target-symbol w "Δ" "ASCII" t)) (bytes (encode-metadata w sym)))
    (assert (= 1 (aref bytes 8)))
    (assert (eq sym (decode-metadata w bytes)))))

;; Small unsigned words coexist with the original sign/magnitude tag.
(let ((w (make-world)))
  (assert (equalp (encode-metadata w 65535) #(69 77 71 49 1 0 0 0 14 255 255)))
  (assert (= 65535 (decode-metadata w #(69 77 71 49 1 0 0 0 3 0 2 0 0 0 255 255))))
  (dolist (n '(-1 65536))
    (let ((bytes (encode-metadata w n)))
      (assert (= 3 (aref bytes 8)))
      (assert (= n (decode-metadata w bytes))))))

;; The root counts too. Its last forward reference must cross from
;; #xffff to #x10000 without truncation. Lengths always occupy four bytes.
(dolist (n '(65535 65536))
  (let* ((w (make-world)) (v (make-array n)))
    (dotimes (i n) (setf (aref v i) i))
    (let ((bytes (encode-metadata w v)))
      (assert (= (if (= n 65535) 15 6) (aref bytes 8)))
      (assert (equalp v (decode-metadata w bytes))))))

(let ((w (make-world)))
  ;; The root and its vector take IDs 0 and 1. The new tail gets N+2.
  (dolist (n '(65533 65534 65535))
    (let ((v (make-array n)))
      (dotimes (i n) (setf (aref v i) i))
      (let* ((root (cons v -1)) (bytes (encode-metadata w root)))
        (assert (= (if (= n 65533) 19 2) (aref bytes 8)))
        (assert (equalp root (decode-metadata w bytes))))
      ;; Both indices fit even though the reachable graph is large.
      (let* ((root (cons v v)) (bytes (encode-metadata w root))
             (copy (decode-metadata w bytes)))
        (assert (= 19 (aref bytes 8)))
        (assert (eq (car copy) (cdr copy))))))
  ;; Both halves may refer to the pair itself. Check every byte and
  ;; forbid reading into the neighboring section even for a valid edge.
  (let* ((bytes (vector 69 77 71 49 1 0 0 0 19 0 0 0 0))
         (copy (decode-metadata w bytes)))
    (assert (and (eq copy (car copy)) (eq copy (cdr copy))))
    (loop for end from 9 below 13 do
      (assert (handler-case (progn (decode-metadata nil bytes 0 end) nil) (error () t))))
    (loop for i from 9 below 13 do
      (setf (aref bytes i) 1)
      (assert (handler-case (progn (decode-metadata nil bytes) nil) (error () t)))
      (setf (aref bytes i) 0))))

(dolist (test '(eq eql equal equalp))
  (let ((w (make-world)))
    (flet ((encode (keys)
             (let ((table (make-hash-table :test test)))
               (dolist (k keys) (setf (gethash k table) (cons k table)))
               (encode-metadata w table))))
      (let* ((bytes (encode '(42 -1 0)))
             (copy (decode-metadata w bytes)))
        (assert (equalp bytes (encode '(0 -1 42))))
        (assert (eq (hash-table-test copy) test))
        (assert (= (hash-table-count copy) 3))
        (assert (eq (cdr (gethash -1 copy)) copy))
        (setf (aref bytes 9) 4)
        (assert (handler-case (progn (decode-metadata w bytes) nil) (error () t)))))))

(let* ((w (make-world))
       (v (make-array 3 :element-type '(unsigned-byte 8) :initial-contents '(0 128 255)))
       (bytes (encode-metadata w (vector v v)))
       (copy (decode-metadata w bytes)))
  (assert (eq (aref copy 0) (aref copy 1)))
  (assert (typep (aref copy 0) '(simple-array (unsigned-byte 8) (3))))
  (assert (equalp v (aref copy 0)))
  (assert (handler-case (progn (decode-metadata w (subseq bytes 0 (1- (length bytes)))) nil)
            (error () t))))

;; Switch from short integers to a longer record and back at a nonzero
;; offset. The long record leaves enough slack for the initial minimum
;; size check even when the final integer crosses the section boundary.
(let* ((bytes #(99 69 77 71 49 5 0 0 0
                14 0 0 14 255 255 8 1 0 0 0 14 0 1 14 255 0 99))
       (end (1- (length bytes))))
  (assert (equalp (decode-metadata nil bytes 1 end)
                  #(0 65535 (:binary32 1) 256 255)))
  (dolist (limit (list (- end 2) (1- end) (1+ end)))
    (assert (handler-case (progn (decode-metadata nil bytes 1 limit) nil)
              (error () t)))))

;; A truncated section cannot borrow even one valid byte from its neighbor.
(let* ((w (make-world)) (bytes (encode-metadata w 42))
       (data (concatenate 'vector #(255) bytes #(255)))
       (end (1+ (length bytes))))
  (assert (= 42 (decode-metadata w data 1 end)))
  (dolist (bounds (list (list 1 (1- end)) (list 1 (1+ end)) (list -1 end)
                        (list end 1) (list 1 (+ end 2))))
    (assert (handler-case (progn (apply #'decode-metadata w data bounds) nil)
              (error () t)))))

(let* ((w (make-world)) (v (vector nil nil)) (inner (vector v)))
  (setf (aref v 0) inner (aref v 1) inner)
  (let* ((nodes (decode-metadata nil (encode-metadata w v)))
         (edges (aref nodes 0))
         (copy (materialize-literal w nodes))
         (reused (materialize-literal w nodes t)))
    (assert (not (eq copy edges)))
    (assert (eq reused edges))
    (assert (eq (aref nodes 0) reused))
    (dolist (root (list copy reused))
      (assert (eq (aref root 0) (aref root 1)))
      (assert (eq root (aref (aref root 0) 0))))))

;; A compact cons can point back to node zero. Its numeric edges
;; must be resolved exactly once, even alongside raw integer literals.
(let* ((w (make-world)) (big (ash 1 80))
       (v (vector 0 big nil nil)) (pair (cons v big)))
  (setf (aref v 2) pair (aref v 3) pair)
  (let* ((nodes (decode-metadata nil (encode-metadata w v)))
         (shell (aref nodes (aref (aref nodes 0) 2)))
         (copy (materialize-literal w nodes)))
    (assert (eql (car shell) 0))
    (assert (not (eq shell (aref copy 2))))
    (let ((reused (materialize-literal w nodes t)))
      (assert (eq shell (aref reused 2)))
      (dolist (root (list copy reused))
        (assert (eql 0 (aref root 0)))
        (assert (eql big (aref root 1)))
        (assert (eq (aref root 2) (aref root 3)))
        (assert (eq root (car (aref root 2))))
        (assert (eql big (cdr (aref root 2))))))))

;; A decoded string already owns its final buffer. A non-consuming
;; caller must still receive an independent copy with shared identity.
(let* ((w (make-world)) (s (copy-seq "Aλ😀"))
       (bytes (encode-metadata w (vector s s)))
       (nodes (decode-metadata nil bytes))
       (text (aref nodes 1))
       (copy (materialize-literal w nodes)))
  (assert (string= text s))
  (assert (eq (aref copy 0) (aref copy 1)))
  (setf (char (aref copy 0) 0) #\Z)
  (let ((root (materialize-literal w nodes t)))
    (assert (eq text (aref root 0)))
    (assert (eq text (aref root 1)))
    (assert (string= text "Aλ😀"))
    (assert (equalp bytes (encode-metadata w root)))))

(let* ((w (make-world)) (bytes (encode-metadata w "A")))
  (assert (equalp bytes #(69 77 71 49 1 0 0 0 5 1 0 0 0 65 0 0 0)))
  (assert (handler-case (progn (decode-metadata nil bytes 0 16) nil) (error () t)))
  (replace bytes #(0 216 0 0) :start1 13)
  (assert (handler-case (progn (decode-metadata nil bytes) nil) (error () t))))

;; FASL record edges can refer back to their parent or share a packed
;; leaf. Neither the completed file nor detached graphs borrow its bytes.
(let* ((w (make-world))
       (bytes (make-array 3 :element-type '(unsigned-byte 8) :initial-contents '(255 0 128)))
       (root (vector bytes nil bytes #())))
  (setf (aref root 1) root)
  (let ((wire (encode-metadata w root (make-hash-table :test #'equal)))
        (snapshot (literal-graph w root t)))
    (assert (equalp wire (encode-metadata w root)))
    (setf (aref bytes 0) 1)
    (dolist (copy (list (decode-metadata w wire) (materialize-literal w snapshot)))
      (assert (eq (aref copy 1) copy))
      (assert (eq (aref copy 0) (aref copy 2)))
      (assert (equalp (aref copy 0) #(255 0 128)))
      (assert (zerop (length (aref copy 3)))))))

;; Packed leaves are values, even when their contents would be invalid
;; graph indices. Only the consuming caller may take their storage.
(let* ((w (make-world))
       (bytes (make-array 2 :element-type '(unsigned-byte 8) :initial-contents '(255 0)))
       (nodes (decode-metadata nil (encode-metadata w (vector bytes #*101 bytes))))
       (octets (second (aref nodes 1))) (bits (aref nodes 2))
       (copy (materialize-literal w nodes)))
  (assert (eq (aref copy 0) (aref copy 2)))
  (setf (aref (aref copy 0) 0) 1 (bit (aref copy 1) 0) 0)
  (let ((reused (materialize-literal w nodes t)))
    (assert (eq (aref reused 0) octets))
    (assert (eq (aref reused 1) bits))
    (assert (eq (aref reused 2) octets))
    (assert (equalp bytes octets))
    (assert (equal bits #*101))))

;; A compact pair may resolve to a keyword-headed cycle. It must never
;; be mistaken for a table record during a later pass. Non-consuming
;; materialization must leave the same graph available for reuse.
(let* ((w (make-world))
       (pair (cons (target-symbol w "KEYWORD" "TABLE" t) nil))
       (root (vector pair pair -42)))
  (setf (cdr pair) pair)
  (let* ((bytes (encode-metadata w root))
         (nodes (decode-metadata nil bytes))
         (first (materialize-literal w nodes))
         (second (materialize-literal w nodes t)))
    (assert (not (eq (aref first 0) (aref second 0))))
    (dolist (copy (list first second))
      (assert (eq (aref copy 0) (aref copy 1)))
      (assert (eq (car pair) (car (aref copy 0))))
      (assert (eq (aref copy 0) (cdr (aref copy 0))))
      (assert (equalp bytes (encode-metadata w copy))))))

;; The packed vector path must validate even the last word and all
;; four bytes of each reference. Keep the adjacent byte addressable.
(let ((bytes (vector 69 77 71 49 1 0 0 0 6 2 0 0 0 0 0 0 0 0 0 0 0)))
  (assert (equalp (aref (decode-metadata nil bytes) 0) #(0 0)))
  (assert (handler-case (progn (decode-metadata nil bytes 0 20) nil) (error () t)))
  (loop for i from 17 to 20 do
    (setf (aref bytes i) 1)
    (assert (handler-case (progn (decode-metadata nil bytes) nil) (error () t)))
    (setf (aref bytes i) 0)))

;; Tables may refer to later tables and complex values. All components
;; must be ready before either table receives its entries.
(let ((w (make-world)) (a (make-hash-table)) (b (make-hash-table)))
  (setf (gethash 0 a) b (gethash 1 b) a
        (gethash 2 a) #C(13 -7) (gethash 3 b) #C(-2 9))
  (let* ((nodes (decode-metadata nil (encode-metadata w a)))
         (copy (materialize-literal w nodes t))
         (other (gethash 0 copy)))
    (assert (eq copy (gethash 1 other)))
    (assert (= (gethash 2 copy) #C(13 -7)))
    (assert (= (gethash 3 other) #C(-2 9)))))

;; An unwrapped vector is never a numeric component, even when empty.
(dolist (tag '(5 6 11 15))
  (let ((bytes (vector 69 77 71 49 2 0 0 0 10 1 0 0 0 1 0 0 0 tag 0 0 0 0)))
    (assert (handler-case (progn (decode-metadata nil bytes) nil) (error () t)))))

;; Reject a dangling cons edge and a complex number that refers to itself.
(dolist (bytes '(#(69 77 71 49 2 0 0 0 2 2 0 0 0 1 0 0 0 3 0 0 0 0 0)
                 #(69 77 71 49 2 0 0 0 10 0 0 0 0 1 0 0 0 3 0 0 0 0 0)))
  (assert (handler-case (progn (decode-metadata nil bytes) nil) (error () t))))

;; EMG1 double records still contain eight little-endian payload bytes.
(let* ((world (make-world))
       (value (binary64-value #xdeadbeef #xfff80123))
       (bytes (encode-metadata world value)))
  (assert (equalp bytes #(69 77 71 49 1 0 0 0 9 239 190 173 222 35 1 248 255)))
  (assert (equal (multiple-value-list (binary64-bits (decode-metadata world bytes)))
                 '(#xdeadbeef #xfff80123))))

(let* ((w (make-world))
       (bytes (encode-metadata w -4611686018427387904)))
  (assert (equalp bytes #(69 77 71 49 1 0 0 0 3 1 8 0 0 0 0 0 0 0 0 0 0 64)))
  (assert (= (decode-metadata w bytes) -4611686018427387904))
  (setf (aref bytes 21) 0)
  (assert (handler-case (progn (decode-metadata w bytes) nil) (error () t))))

(let ((w (make-world)))
  (dolist (code '(0 #xd7ff #xe000 #x10ffff))
    (let ((c (code-char code)))
      (assert (eql c (decode-metadata w (encode-metadata w c))))))
  (dolist (code '(#xd800 #xdfff #x110000 #xffffffff))
    (let ((bytes (encode-metadata w #\a)))
      (dotimes (i 4) (setf (aref bytes (+ 9 i)) (ldb (byte 8 (* 8 i)) code)))
      (assert (handler-case (progn (decode-metadata nil bytes) nil) (error () t)))))
  (dolist (n '(0 1 -1 255 -256 4611686018427387903 -4611686018427387903))
    (assert (= n (decode-metadata w (encode-metadata w n)))))
  ;; Cross every byte boundary and exercise all 256 high-byte entries,
  ;; including indices above 255 and a large host-only magnitude.
  (let ((values (coerce (append (loop for i below 256 collect (+ 37 (ash i 8)))
                                (loop for i from 2 to 10 collect (- (ash 1 (* i 8)))))
                        'vector)))
    (assert (equalp values (decode-metadata w (encode-metadata w values))))))

(defun fixture-session ()
  (let ((w (make-world)))
    (define-package w "SCHEMA" :use '("CL"))
    (select-package w "SCHEMA")
    (new-session w)))

(defun read-bytes (path)
  (with-open-file (in path :element-type '(unsigned-byte 8))
    (let ((v (make-array (file-length in) :element-type '(unsigned-byte 8))))
      (assert (= (read-sequence v in) (length v)))
      v)))

(defun consumer-code (s)
  (flet ((parse (form) (with-input-from-string (in form) (read-target (session-world s) in))))
    ;; Match consumer-local definition IDs in the two compilation paths.
    (setf (fill-pointer (session-actions s)) 0)
    (with-input-from-string (input
        "(defstruct (leaf (:include child (x 3))) z)
         (defun update (object) (setf (base-x object) 9))")
      (let* ((slots (list (cons (parse "(setf base-x)") 0) (cons (parse "never-run") 1)))
             (objects (compile-seed-file s input slots)))
        (assert (assoc (parse "update") objects))
        (assert (assoc (parse "make-leaf") objects))
        (apply #'concatenate '(vector (unsigned-byte 8)) (mapcar #'cdr objects))))))

(defun produce-interface (path source)
  (let ((s (fixture-session)))
    (with-open-file (in source) (process-source s in))
    (with-open-file (out path :direction :output :element-type '(unsigned-byte 8))
      (write-sequence (encode-structure-interface s) out))
    (with-open-file (out (concatenate 'string path ".native")
                         :direction :output :element-type '(unsigned-byte 8))
      (write-sequence (consumer-code s) out))))

(defun reject-interface (bytes)
  (let ((s (fixture-session)))
    (assert (handler-case (progn (import-structure-interface s bytes) nil)
              (error () t)))
    (assert (zerop (length (session-layout-order s))))
    (assert (zerop (hash-table-count (session-layouts s))))
    (assert (zerop (hash-table-count (session-functions s))))))

(defun consume-interface (path)
  (let* ((bytes (read-bytes path))
         (s (import-structure-interface (fixture-session) bytes))
         (w (session-world s)))
    (assert (equalp bytes (encode-structure-interface s)))
    (assert (zerop (length (session-actions s))))
    (assert (zerop (hash-table-count (session-macros s))))
    (flet ((parse (form) (with-input-from-string (in form) (read-target w in))))
      (let* ((base (gethash (parse "base") (session-layouts s)))
             (ctor (first (getf base :constructors)))
             (var (second (first (second (getf ctor :lambda-list)))))
             (writer (parse "(setf base-x)")))
        (assert (and (null (symbol-package var)) (eq var (first (getf ctor :values)))))
        (assert (gethash writer (session-functions s)))
        (assert (not (gethash (parse "(setf base-id)") (session-functions s))))
        (assert (equal (getf base :documentation) "λ😀"))
        (assert (not (gethash (parse "make-base") (session-helpers s))))
        (let ((reference (read-bytes (concatenate 'string path ".native"))))
          (assert (equalp reference (consumer-code s))))
        (assert (equal (structure-lineage (session-layouts s) (parse "leaf"))
                       (parse "(leaf child base)")))))
    (reject-interface (subseq bytes 0 (1- (length bytes))))
    (reject-interface (concatenate '(vector (unsigned-byte 8)) bytes #(0)))
    (dolist (index '(0 4 8 13))
      (let ((bad (copy-seq bytes)))
        (fill bad 255 :start index :end (+ 4 index))
        (reject-interface bad)))
    (dolist (change '(:parent :index :writer :version :collision :accessor :constructor))
      (let* ((root (decode-metadata w bytes))
             (child (aref (aref root 2) 1))
             (slot (second (getf child :slots))))
        (ecase change
          (:parent (setf (getf child :parent) (getf child :name)))
          (:index (setf (getf slot :index) 19))
          (:writer (setf (getf slot :read-only) nil))
          (:collision (setf (getf child :predicate) (getf (aref (aref root 2) 0) :predicate)))
          (:accessor (setf (getf slot :accessor) (list :fake (getf slot :accessor))))
          (:constructor (setf (getf (first (getf child :constructors)) :values) nil))
          (:version (setf (aref root 1) 2)))
        (reject-interface (encode-metadata w root))))
    (format t "Imported structure interface and emitted native consumer.~%")))

(defun compiler-interfaces ()
  (let ((s (new-session)))
    (dolist (path (sort (append (directory "../../compiler/*.lisp")
                                (directory "../../compiler/bootstrap/*.lisp"))
                        #'string< :key #'namestring))
      (with-open-file (in path)
        (loop for pos = (file-position in) for line = (read-line in nil nil)
              while line when (eql 0 (search "(defstruct " line)) do
                (file-position in pos)
                (process-top-level s (read-target (session-world s) in)))))
    (let* ((bytes (encode-structure-interface s))
           (restored (import-structure-interface (new-session) bytes)))
      (assert (>= (length (session-layout-order restored)) 47))
      (assert (equalp bytes (encode-structure-interface restored)))
      (format t "Round-tripped ~D compiler layouts in ~D bytes.~%"
              (length (session-layout-order restored)) (length bytes)))))

(let* ((w (make-world)) (private (make-symbol "X"))
       (graph (vector nil private private (make-symbol "X") #*01011 #\A
                      0 (- (ash 1 120)) 9/17 -0.0f0 -0.0d0 #c(1 2) "aλ😀")))
  (setf (aref graph 0) graph)
  (let* ((bytes (encode-metadata w graph)) (copy (decode-metadata (make-world) bytes)))
    (assert (eq copy (aref copy 0)))
    (assert (eq (aref copy 1) (aref copy 2)))
    (assert (not (eq (aref copy 1) (aref copy 3))))
    (assert (equalp bytes (encode-metadata w copy)))))

(destructuring-bind (program abi path &optional source) sb-ext:*posix-argv*
  (declare (ignore program abi))
  (if source (produce-interface path source)
      (progn (consume-interface path) (compiler-interfaces))))
