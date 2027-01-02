;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;; Ironclad block tests adapted from Evergreen c0926876 crypto_primitives_cli.
(defun padded-abc (n)
  (let ((block (make-array n :element-type '(unsigned-byte 8) :initial-element 0)))
    (replace block '(97 98 99 128))
    (setf (aref block (1- n)) 24)
    block))

(let* ((a (vector #x6a09e667 #xbb67ae85 #x3c6ef372 #xa54ff53a
                    #x510e527f #x9b05688c #x1f83d9ab #x5be0cd19))
       (b (copy-seq a))
       (words (make-array 16 :initial-element 0)))
  (setf (aref words 0) #x61626380 (aref words 15) 24)
  (assert (null (egcl-ext:crypto-sha256-block a (padded-abc 64) 0)))
  (egcl-ext:crypto-sha256-words b words)
  (assert (equalp a b))
  (assert (equalp a (vector #xba7816bf #x8f01cfea #x414140de #x5dae2223
                    #xb00361a3 #x96177a9c #xb410ff61 #xf20015ad))))

(let* ((a (vector #x6a09e667f3bcc908 #xbb67ae8584caa73b #x3c6ef372fe94f82b #xa54ff53a5f1d36f1
                    #x510e527fade682d1 #x9b05688c2b3e6c1f #x1f83d9abfb41bd6b #x5be0cd19137e2179))
       (b (copy-seq a))
       (words (make-array 16 :initial-element 0)))
  (setf (aref words 0) #x6162638000000000 (aref words 15) 24)
  (assert (null (egcl-ext:crypto-sha512-block a (padded-abc 128) 0)))
  (egcl-ext:crypto-sha512-words b words)
  (assert (equalp a b))
  (assert (equalp a (vector #xddaf35a193617aba #xcc417349ae204131 #x12e6fa4e89a97ea2 #x0a9eeee64b55d39a
                    #x2192992a274fc1a8 #x36ba3c23a3feebbd #x454d4423643ce80e #x2a9ac94fa54ca49f))))

(let ((a (make-array 25 :initial-element 0))
      (b (make-array 25 :initial-element 0))
      (block (make-array 136 :element-type '(unsigned-byte 8) :initial-element 0)))
  (setf (aref block 0) 6 (aref block 135) 128 (aref b 0) 6 (aref b 16) (ash 128 56))
  (egcl-ext:crypto-keccak-absorb a 136 block 0)
  (egcl-ext:crypto-keccak-f1600 b)
  (assert (equalp a b))
  (assert (= (aref a 0) #x66d71ebff8c6ffa7)))

(let ((acc (vector 3 136 218 206 96 182 163 146 243 40 194 185 113 178 254 120))
      (h #(102 233 75 212 239 138 44 59 136 76 250 89 202 52 43 46)))
  (egcl-ext:crypto-ghash-mul acc h)
  (setf (aref acc 15) (logxor (aref acc 15) 128))
  (egcl-ext:crypto-ghash-mul acc h)
  (assert (equalp acc #(243 140 187 26 214 146 35 220 195 69 122 229 182 176 248 133))))

;; Both AES entry points must handle overlapping input and output.
(let ((keys (make-array 60 :initial-element 0))
      (data (make-array 18 :element-type '(unsigned-byte 8) :initial-element 0)))
  (egcl-ext:crypto-aes-encrypt-block keys 10 data 0 data 2)
  (egcl-ext:crypto-aes-decrypt-block keys 10 data 2 data 0)
  (assert (every #'zerop (subseq data 0 16))))
(assert (handler-case (egcl-ext:crypto-ghash-mul #(0) #(1)) (type-error () t)))
(assert (handler-case (egcl-ext:crypto-keccak-f1600) (program-error () t)))

;; Ironclad declares its states, keys and message schedules, so they arrive
;; as packed vectors. A kernel must read and write those as it does a
;; general vector, and reject a word the declared element cannot hold.
(flet ((packed (type contents)
         (make-array (length contents) :element-type type :initial-contents contents)))
  (let ((a (packed '(unsigned-byte 32)
                   '(#x6a09e667 #xbb67ae85 #x3c6ef372 #xa54ff53a
                     #x510e527f #x9b05688c #x1f83d9ab #x5be0cd19)))
        (words (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)))
    (setf (aref words 0) #x61626380 (aref words 15) 24)
    (let ((b (copy-seq a)))
      (egcl-ext:crypto-sha256-block a (padded-abc 64) 0)
      (egcl-ext:crypto-sha256-words b words)
      (assert (equalp a b)))
    (assert (equalp a (vector #xba7816bf #x8f01cfea #x414140de #x5dae2223
                              #xb00361a3 #x96177a9c #xb410ff61 #xf20015ad))))
  (let ((a (packed '(unsigned-byte 64)
                   '(#x6a09e667f3bcc908 #xbb67ae8584caa73b #x3c6ef372fe94f82b #xa54ff53a5f1d36f1
                     #x510e527fade682d1 #x9b05688c2b3e6c1f #x1f83d9abfb41bd6b #x5be0cd19137e2179))))
    (egcl-ext:crypto-sha512-block a (padded-abc 128) 0)
    (assert (equalp a (vector #xddaf35a193617aba #xcc417349ae204131 #x12e6fa4e89a97ea2 #x0a9eeee64b55d39a
                              #x2192992a274fc1a8 #x36ba3c23a3feebbd #x454d4423643ce80e #x2a9ac94fa54ca49f))))
  (let ((a (make-array 25 :element-type '(unsigned-byte 64) :initial-element 0))
        (b (make-array 25 :element-type '(unsigned-byte 64) :initial-element 0))
        (block (make-array 136 :element-type '(unsigned-byte 8) :initial-element 0)))
    (setf (aref block 0) 6 (aref block 135) 128 (aref b 0) 6 (aref b 16) (ash 128 56))
    (egcl-ext:crypto-keccak-absorb a 136 block 0)
    (egcl-ext:crypto-keccak-f1600 b)
    (assert (equalp a b))
    (assert (= (aref a 0) #x66d71ebff8c6ffa7)))
  (let ((keys (make-array 60 :element-type '(unsigned-byte 32) :initial-element 0))
        (data (make-array 18 :element-type '(unsigned-byte 8) :initial-element 0)))
    (egcl-ext:crypto-aes-encrypt-block keys 10 data 0 data 2)
    (egcl-ext:crypto-aes-decrypt-block keys 10 data 2 data 0)
    (assert (every #'zerop (subseq data 0 16))))
  ;; A Keccak lane does not fit a 32-bit element, and a state must be whole.
  (let ((narrow (make-array 25 :element-type '(unsigned-byte 32) :initial-element 0)))
    (assert (handler-case (egcl-ext:crypto-keccak-f1600 narrow) (type-error () t)))
    (assert (every #'zerop narrow)))
  (assert (handler-case (egcl-ext:crypto-keccak-f1600
                         (make-array 24 :element-type '(unsigned-byte 64) :initial-element 0))
            (type-error () t)))
  (assert (handler-case (egcl-ext:crypto-keccak-f1600
                         (make-array 25 :element-type 'double-float :initial-element 0d0))
            (type-error () t))))
