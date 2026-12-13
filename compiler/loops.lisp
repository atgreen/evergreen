;;; Natural loops in the general T2 graph.
(in-package #:egcl.xc)

(defstruct natural-loop header preheader backedges blocks exits parent)

(defun loop-backedges (header)
  (loop for edge in (bb-incoming header)
        when (dominates-block-p header (arc-from edge)) collect edge))

(defun dedicated-preheader (entries)
  (when (and entries (null (rest entries)))
    (let ((pred (arc-from (first entries))))
      (unless (rest (bb-outgoing pred)) pred))))

(defun normalize-loop-entries (cfg)
  ;; Split before phi placement. Outside definitions merge in the new
  ;; block while the header retains exactly the loop-carried merge.
  ;; Preserve edge identity and kind at each original branch site.
  (let (changed)
    (dolist (header (cfg-blocks cfg))
      (let ((backs (loop-backedges header)))
        (when backs
          (let ((entries (remove-if (lambda (e) (dominates-block-p header (arc-from e)))
                                    (bb-incoming header))))
            (assert entries)
            (unless (dedicated-preheader entries)
              (let ((pre (make-basic-block :incoming entries :canonical (bb-canonical header))))
                (dolist (e entries) (setf (arc-to e) pre))
                (setf (bb-incoming header) backs changed t)
                (connect-blocks pre header :next)))))))
    (when changed
      (setf (cfg-blocks cfg) (reachable-blocks (cfg-entry cfg)))
      (compute-dominance cfg)))
  cfg)

(defun collect-natural-loop (header backs)
  ;; Walk backwards from every latch, stopping at the common header.
  ;; Mark on enqueue so even a self-edge cannot pull in the preheader.
  (let ((seen (make-hash-table)) (blocks (list header)) work exits)
    (setf (gethash header seen) t)
    (flet ((enqueue (edge)
             (let ((b (arc-from edge)))
               (unless (gethash b seen)
                 (assert (dominates-block-p header b))
                 (setf (gethash b seen) t)
                 (push b work)
                 (push b blocks)))))
      (mapc #'enqueue backs)
      (loop while work do (mapc #'enqueue (bb-incoming (pop work)))))
    (setf blocks (sort blocks #'< :key #'bb-index))
    (dolist (b blocks)
      (dolist (edge (bb-outgoing b))
        (unless (gethash (arc-to edge) seen) (push edge exits))))
    (make-natural-loop
     :header header :blocks blocks :backedges backs :exits (nreverse exits)
     :preheader (dedicated-preheader
                 (remove-if (lambda (e) (gethash (arc-from e) seen))
                            (bb-incoming header))))))

(defun discover-loops (cfg)
  ;; Outer headers dominate inner ones and hence precede them in RPO.
  (let ((innermost (make-hash-table)))
    (loop for header in (cfg-blocks cfg) for backs = (loop-backedges header)
          when backs collect
            (let ((region (collect-natural-loop header backs)))
              (setf (natural-loop-parent region) (gethash header innermost))
              (dolist (b (natural-loop-blocks region))
                (setf (gethash b innermost) region))
              region))))

(defun build-loop-ssa (core definition revision)
  (let ((cfg (normalize-loop-entries (compute-dominance (build-cfg core)))))
    (setf (cfg-definition cfg) definition (cfg-revision cfg) revision)
    (place-phis (compute-liveness (compute-block-uses cfg)))
    (verify-cfg-ssa (rename-cfg cfg))
    (let ((regions (discover-loops cfg)))
      (assert (every #'natural-loop-preheader regions))
      (values cfg regions))))
