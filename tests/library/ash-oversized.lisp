#+egcl (handler-case (ash (expt 2 100) (expt 2 61)) (serious-condition () :refused)) #-egcl :refused
#+egcl (handler-case (ash -7 (expt 2 61)) (serious-condition () :refused)) #-egcl :refused
(integer-length (ash (expt 3 50) 1000))
(ash (expt 2 100) (- (expt 2 61)))
(ash 0 (expt 2 61))
