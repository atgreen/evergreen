;;;; Fiber vs thread benchmark driver for Evergreen Common Lisp (egcl).
;;;;
;;;; Run with:  FIBER_BENCH_ARGS="--concurrency 100,1000 ..." ../../target/release/egcl --no-init --load run-benchmarks.lisp
;;;;
;;;; egcl's --load mode does not accept trailing "--" application arguments,
;;;; so arguments come from the FIBER_BENCH_ARGS environment variable
;;;; (whitespace separated).  Arguments after a literal "--" on the egcl
;;;; command line are also honoured if the runtime passes them through.

(defpackage :fiber-bench
  (:use :cl))

(in-package :fiber-bench)

(defun now-seconds ()
  (/ (float (get-internal-real-time) 1d0)
     internal-time-units-per-second))

(defun split-string (string char)
  (let ((start 0)
        (parts '()))
    (loop for pos = (position char string :start start)
          do (if pos
                 (progn
                   (push (subseq string start pos) parts)
                   (setf start (1+ pos)))
                 (return)))
    (push (subseq string start) parts)
    (nreverse parts)))

(defun parse-int-list (text)
  (mapcar #'parse-integer (split-string text #\,)))

(defun percentile (vector p)
  (let* ((n (length vector))
         (copy (sort (copy-seq vector) #'<))
         (idx (min (1- n)
                   (max 0 (floor (* p (1- n)))))))
    (aref copy idx)))

(defun mean (vector)
  (let ((sum 0d0))
    (dotimes (i (length vector) (/ sum (max 1 (length vector))))
      (incf sum (aref vector i)))))

(defun format-float (x)
  (if x
      (format nil "~,6f" x)
      ""))

(defun format-int (x)
  (if x
      (format nil "~D" x)
      ""))

(defun parse-status-kb-value (line prefix)
  (when (and (>= (length line) (length prefix))
             (string= line prefix :end1 (length prefix) :end2 (length prefix)))
    (parse-integer line :start (length prefix) :junk-allowed t)))

(defun read-proc-status-memory ()
  (handler-case
      (with-open-file (in #P"/proc/self/status" :direction :input)
        (let ((rss nil)
              (hwm nil))
          (loop for line = (read-line in nil nil)
                while line do
                  (let ((rss-val (parse-status-kb-value line "VmRSS:"))
                        (hwm-val (parse-status-kb-value line "VmHWM:")))
                    (when rss-val (setf rss rss-val))
                    (when hwm-val (setf hwm hwm-val))))
          (list :rss-kb rss :hwm-kb hwm)))
    (error ()
      (list :rss-kb nil :hwm-kb nil))))

;;; egcl exposes process-wide counters through EGCL-PRIM:CLOCK (the same
;;; source CL:TIME reports from): selector 5 is bytes allocated, selector 6 is
;;; cumulative GC time in microseconds.  egcl has a single GC time counter, so
;;; it feeds both the gc_run_ms and gc_real_ms columns.
(defconstant +clock-bytes-allocated+ 5)
(defconstant +clock-gc-microseconds+ 6)

(defun gc-time-us->ms (value)
  (/ (float value 1d0) 1000d0))

(defun read-runtime-metrics ()
  (let ((mem (read-proc-status-memory))
        (gc-us (egcl-prim:clock +clock-gc-microseconds+)))
    (list :rss-kb (getf mem :rss-kb)
          :hwm-kb (getf mem :hwm-kb)
          :bytes-consed (egcl-prim:clock +clock-bytes-allocated+)
          :gc-run-time gc-us
          :gc-real-time gc-us)))

(defun metric-delta (before after)
  (let ((rss-before (getf before :rss-kb))
        (rss-after (getf after :rss-kb))
        (hwm-before (getf before :hwm-kb))
        (hwm-after (getf after :hwm-kb))
        (consed-before (getf before :bytes-consed))
        (consed-after (getf after :bytes-consed))
        (gc-run-before (getf before :gc-run-time))
        (gc-run-after (getf after :gc-run-time))
        (gc-real-before (getf before :gc-real-time))
        (gc-real-after (getf after :gc-real-time)))
    (list :rss-before-kb rss-before
          :rss-after-kb rss-after
          :hwm-before-kb hwm-before
          :hwm-after-kb hwm-after
          :hwm-delta-kb (and hwm-before hwm-after (- hwm-after hwm-before))
          :bytes-consed-before consed-before
          :bytes-consed-after consed-after
          :bytes-consed-delta (and consed-before consed-after (- consed-after consed-before))
          :gc-run-ms (and gc-run-before gc-run-after
                          (gc-time-us->ms (- gc-run-after gc-run-before)))
          :gc-real-ms (and gc-real-before gc-real-after
                           (gc-time-us->ms (- gc-real-after gc-real-before))))))

(defun make-task (scenario mode iterations sleep-seconds mutex counter)
  (ecase scenario
    (:sleep
     (lambda ()
       (dotimes (_ iterations)
         (declare (ignore _))
         (sleep sleep-seconds))))
    (:yield
     (lambda ()
       (dotimes (_ iterations)
         (declare (ignore _))
         (if (eq mode :fibers)
             (egcl-fiber:fiber-yield)
             (egcl-thread:thread-yield)))))
    (:mutex
     (lambda ()
       (dotimes (_ iterations)
         (declare (ignore _))
         (egcl-thread:with-mutex (mutex)
           (incf (car counter))))))))

(defun run-threads (scenario concurrency iterations sleep-seconds)
  (let* ((latencies (make-array concurrency :element-type 'double-float :initial-element 0d0))
         (errors 0)
         (mutex (egcl-thread:make-mutex :name "bench-mutex"))
         (counter (list 0))
         (threads '())
         (task (make-task scenario :threads iterations sleep-seconds mutex counter))
         (start (now-seconds)))
    (dotimes (i concurrency)
      (let ((idx i))
        (push (egcl-thread:make-thread
               (lambda ()
                 (let ((t0 (now-seconds)))
                   (prog1
                       (handler-case
                           (progn (funcall task) :ok)
                         (error () :error))
                     (setf (aref latencies idx) (- (now-seconds) t0)))))
               :name (format nil "bench-thread-~D" idx))
              threads)))
    (dolist (thread threads)
      (unless (eq :ok (egcl-thread:join-thread thread))
        (incf errors)))
    (let* ((total (- (now-seconds) start))
           (throughput (/ (float concurrency 1d0) (max total 1d-9))))
      (list :total total
            :throughput throughput
            :latencies latencies
            :errors errors))))

(defun run-fibers (scenario concurrency iterations sleep-seconds carriers)
  (let* ((latencies (make-array concurrency :element-type 'double-float :initial-element 0d0))
         (errors 0)
         (mutex (egcl-thread:make-mutex :name "bench-mutex"))
         (counter (list 0))
         (task (make-task scenario :fibers iterations sleep-seconds mutex counter))
         (fibers
           (loop for i below concurrency
                 collect
                 (let ((idx i))
                   (egcl-fiber:make-fiber
                    (lambda ()
                      (let ((t0 (now-seconds)))
                        (prog1
                            (handler-case
                                (progn (funcall task) :ok)
                              (error () :error))
                          (setf (aref latencies idx) (- (now-seconds) t0)))))
                    :name (format nil "bench-fiber-~D" idx)))))
         (start (now-seconds))
         (results (egcl-fiber:run-fibers fibers :carrier-count carriers)))
    (dolist (result results)
      (unless (eq result :ok)
        (incf errors)))
    (let* ((total (- (now-seconds) start))
           (throughput (/ (float concurrency 1d0) (max total 1d-9))))
      (list :total total
            :throughput throughput
            :latencies latencies
            :errors errors))))

(defun run-one (mode scenario concurrency iterations sleep-seconds carriers)
  (let ((result
          (ecase mode
            (:threads (run-threads scenario concurrency iterations sleep-seconds))
            (:fibers (run-fibers scenario concurrency iterations sleep-seconds carriers)))))
    (let* ((latencies (getf result :latencies))
           (lat-ms (map 'vector (lambda (x) (* x 1000d0)) latencies)))
      (list :status "ok"
            :mode mode
            :scenario scenario
            :concurrency concurrency
            :iterations iterations
            :sleep-ms (* sleep-seconds 1000d0)
            :carriers carriers
            :total (getf result :total)
            :throughput (getf result :throughput)
            :lat-mean (mean lat-ms)
            :lat-p50 (percentile lat-ms 0.50d0)
            :lat-p99 (percentile lat-ms 0.99d0)
            :errors (getf result :errors)
            :message ""))))

(defun run-one-safe (mode scenario concurrency iterations sleep-seconds carriers)
  (let ((before (read-runtime-metrics)))
    (append
     (handler-case
         (run-one mode scenario concurrency iterations sleep-seconds carriers)
       (error (e)
         (list :status "error"
               :mode mode
               :scenario scenario
               :concurrency concurrency
               :iterations iterations
               :sleep-ms (* sleep-seconds 1000d0)
               :carriers carriers
               :total nil
               :throughput nil
               :lat-mean nil
               :lat-p50 nil
               :lat-p99 nil
               :errors 1
               :message (princ-to-string e))))
     (metric-delta before (read-runtime-metrics)))))

(defun scenario-config (name)
  (ecase name
    (:sleep (list :iterations 20 :sleep-seconds 0.001d0 :description "20x sleep(1ms)"))
    (:yield (list :iterations 200 :sleep-seconds 0d0 :description "200x cooperative yield"))
    (:mutex (list :iterations 400 :sleep-seconds 0d0 :description "400x contended mutex increments"))))

(defun whitespace-p (char)
  (member char '(#\Space #\Tab #\Newline #\Return)))

(defun split-words (text)
  (loop with start = 0
        for begin = (position-if-not #'whitespace-p text :start start)
        while begin
        collect (let ((end (or (position-if #'whitespace-p text :start begin)
                               (length text))))
                  (prog1 (subseq text begin end)
                    (setf start end)))))

(defun command-line-arguments ()
  (let ((env (egcl-ext:getenv "FIBER_BENCH_ARGS"))
        (argv (member "--" (egcl-ext:raw-command-line-arguments) :test #'string=)))
    (append (and env (split-words env))
            (cdr argv))))

(defun parse-args ()
  (let ((args (command-line-arguments))
        (config (list :output "results/benchmark.csv"
                      :concurrency '(100 500 1000)
                      :repeats 3
                      :carriers 4
                      :append nil
                      :quiet nil
                      :modes '(:fibers :threads)
                      :scenarios '(:yield :sleep))))
    (loop while args
          for arg = (pop args)
          do
             (cond
               ((string= arg "--output")
                (setf (getf config :output) (pop args)))
               ((string= arg "--concurrency")
                (setf (getf config :concurrency) (parse-int-list (pop args))))
               ((string= arg "--repeats")
                (setf (getf config :repeats) (parse-integer (pop args))))
               ((string= arg "--carriers")
                (setf (getf config :carriers) (parse-integer (pop args))))
               ((string= arg "--append")
                (setf (getf config :append) t))
               ((string= arg "--quiet")
                (setf (getf config :quiet) t))
               ((string= arg "--modes")
                (setf (getf config :modes)
                      (mapcar (lambda (x)
                                (ecase (intern (string-upcase x) :keyword)
                                  (:FIBERS :fibers)
                                  (:THREADS :threads)))
                              (split-string (pop args) #\,))))
               ((string= arg "--scenarios")
                (setf (getf config :scenarios)
                      (mapcar (lambda (x)
                                (ecase (intern (string-upcase x) :keyword)
                                  (:SLEEP :sleep)
                                  (:YIELD :yield)
                                  (:MUTEX :mutex)))
                              (split-string (pop args) #\,))))
               (t
                (error "Unknown argument: ~A" arg))))
    config))

(defun write-header (stream)
  (format stream
          "timestamp,mode,scenario,concurrency,repeats,iterations,sleep_ms,carrier_count,total_s,throughput_ops_s,lat_mean_ms,lat_p50_ms,lat_p99_ms,rss_before_kb,rss_after_kb,hwm_before_kb,hwm_after_kb,hwm_delta_kb,bytes_consed_before,bytes_consed_after,bytes_consed_delta,gc_run_ms,gc_real_ms,errors,status,message~%"))

(defun csv-escape (text)
  (if (or (search "," text) (search "\"" text) (search (string #\Newline) text))
      (format nil "\"~A\"" (substitute #\' #\" text))
      text))

(defun write-row (stream row repeat)
  (format stream
          "~A,~(~A~),~(~A~),~D,~D,~D,~A,~D,~A,~A,~A,~A,~A,~A,~A,~A,~A,~A,~A,~A,~A,~A,~A,~D,~A,~A~%"
          (get-universal-time)
          (getf row :mode)
          (getf row :scenario)
          (getf row :concurrency)
          repeat
          (getf row :iterations)
          (format-float (getf row :sleep-ms))
          (getf row :carriers)
          (format-float (getf row :total))
          (format-float (getf row :throughput))
          (format-float (getf row :lat-mean))
          (format-float (getf row :lat-p50))
          (format-float (getf row :lat-p99))
          (format-int (getf row :rss-before-kb))
          (format-int (getf row :rss-after-kb))
          (format-int (getf row :hwm-before-kb))
          (format-int (getf row :hwm-after-kb))
          (format-int (getf row :hwm-delta-kb))
          (format-int (getf row :bytes-consed-before))
          (format-int (getf row :bytes-consed-after))
          (format-int (getf row :bytes-consed-delta))
          (format-float (getf row :gc-run-ms))
          (format-float (getf row :gc-real-ms))
          (getf row :errors)
          (getf row :status)
          (csv-escape (getf row :message))))

(defun run-benchmarks ()
  (unless (and (find-package "EGCL-FIBER") (find-package "EGCL-THREAD"))
    (error "This Lisp does not provide EGCL-FIBER/EGCL-THREAD. Run under egcl."))
  (let* ((config (parse-args))
         (output (getf config :output))
         (modes (getf config :modes))
         (scenarios (getf config :scenarios))
         (concurrency-list (getf config :concurrency))
         (repeats (getf config :repeats))
         (carriers (getf config :carriers))
         (appendp (getf config :append))
         (quietp (getf config :quiet))
         (exists (probe-file output)))
    (ensure-directories-exist output)
    (with-open-file (stream output
                            :direction :output
                            :if-exists (if appendp :append :supersede)
                            :if-does-not-exist :create)
      (when (or (not appendp) (not exists))
        (write-header stream))
      (dolist (scenario scenarios)
        (let* ((scfg (scenario-config scenario))
               (iterations (getf scfg :iterations))
               (sleep-seconds (getf scfg :sleep-seconds)))
          (unless quietp
            (format t "~&Scenario ~A (~A)~%" scenario (getf scfg :description)))
          (dolist (concurrency concurrency-list)
            (unless quietp
              (format t "  Concurrency ~D~%" concurrency))
            (dotimes (repeat repeats)
              (dolist (mode modes)
                (unless quietp
                  (format t "    [~D/~D] ~A ...~%" (1+ repeat) repeats mode))
                (let ((row (run-one-safe mode scenario concurrency iterations sleep-seconds carriers)))
                  (write-row stream row (1+ repeat))
                  (finish-output stream))))))))))

(run-benchmarks)
