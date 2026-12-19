;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

;;; Unicode character names, as SBCL spells them: serapeum's strings.lisp
;;; reads #\No-break_space, #\Line_Separator and #\Paragraph_Separator.
(mapcar #'char-code (list #\No-break_space #\Line_Separator #\Paragraph_Separator #\Vt #\GRINNING_FACE))
(mapcar #'char-name (mapcar #'code-char '(#xA0 #x2028 #x2029 #x85 #x9F #x80 #x4E00 #xAC00 #xD7A3 #xE000 #x1F600 #xFFFF)))
(mapcar (lambda (n) (let ((c (name-char n))) (and c (char-code c)))) '("No-break_space" "latin small letter a" "Latin_Small_Letter_A" "LINE SEPARATOR" "next-line" "Application-Program-Command" "hangul_syllable_ga" "U+00A0" "U4E00" "No_such_character_name"))
(loop for code in '(#xA0 #x2028 #x1F600 #xAC01 #x85 #x9F) always (eql (code-char code) (name-char (char-name (code-char code)))))
(char-name (code-char 11))
