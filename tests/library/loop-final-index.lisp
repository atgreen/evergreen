;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
;;; Babel returns the exhausted index alongside its UTF-8 byte count.
(multiple-value-list (loop with n fixnum = 0 for i fixnum from 0 below 2 do (incf n) finally (return (values n i))))
(loop for i from 10 downto 0 by 3 finally (return i))
(loop for i from 1 to 5 finally (return i))
(loop for i from 10 above 0 finally (return i))
