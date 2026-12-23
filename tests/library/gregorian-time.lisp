;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(loop for y in '(1900 1904 1999 2000 2001 2100 2200 2300 2400) collect (subseq (multiple-value-list (decode-universal-time (encode-universal-time 0 0 0 1 3 y 0) 0)) 3 7))
(loop for y in '(1900 1904 1999 2000 2001 2100 2200 2300 2400) collect (subseq (multiple-value-list (decode-universal-time (1- (encode-universal-time 0 0 0 1 3 y 11/2)) 11/2)) 3 7))
