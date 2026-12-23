;;; SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
;;; SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

(progn (require :asdf) nil)
(progn (uiop:run-program "rm -rf ds && mkdir -p ds/tree/sub ds/outside && touch ds/tree/f.txt ds/tree/sub/x ds/outside/keep && ln -s ../outside ds/tree/out && ln -s ../outside/keep ds/tree/kl && ln -s missing ds/tree/dangle") nil)
(progn (defun ds-rel (paths) (sort (mapcar (lambda (p) (enough-namestring p (truename "ds/"))) paths) #'string<)) nil)
(ds-rel (directory "ds/tree/*.*"))
(ds-rel (directory "ds/tree/*.*" :resolve-symlinks nil))
(ds-rel (directory "ds/tree/*"))
(ds-rel (directory "ds/tree/*" :resolve-symlinks nil))
(ds-rel (directory "ds/tree/*/"))
(ds-rel (directory "ds/tree/*/" :resolve-symlinks nil))
(ds-rel (directory "ds/tree/out/*.*"))
(ds-rel (directory "ds/tree/out/*.*" :resolve-symlinks nil))
(ds-rel (directory "ds/tree/*/*.*" :resolve-symlinks nil))
(ds-rel (directory "ds/tree/**/*.*" :resolve-symlinks nil))
(ds-rel (directory "ds/tree/out/" :resolve-symlinks nil))
(ds-rel (directory "ds/tree/*.txt" :resolve-symlinks nil))
(progn (uiop:run-program "rm -rf ds") nil)
