# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Force an update conflict with a rendezvous so retries are observable."""
from clojure_reference import binary, compare

compare("""
(def ^:dynamic *scope* :root)
(let [ready (promise) resume (promise) done (promise) seen (atom [])
      listener (fn [v] (cond (= v :pause) (do (deliver ready *scope*) (deref resume 10000 nil))
                             (= v :stop) (deliver done @seen)
                             :else (swap! seen conj v)))
      broken (fn [_] (throw (ex-info "broken" {})))]
  (prn (add-tap listener) (add-tap listener) (add-tap broken))
  (prn (binding [*scope* :caller] (tap> :pause)) (deref ready 5000 :timeout))
  (let [values (vec (concat [nil false] (range 1021)))]
    (prn (every? true? (mapv tap> values)) (tap> :stop) (tap> :overflow))
    (deliver resume nil)
    (prn (= values (deref done 10000 :timeout))))
  (prn (remove-tap listener) (remove-tap broken)))
(prn (mapv #(instance? clojure.lang.IPending %)
           [(lazy-seq [1]) (promise) (delay 1) (future 2) (atom 0) nil]))
(let [done (promise) seen (atom [])
      send-next (fn again [v] (swap! seen conj v) (remove-tap again) (tap> :next))
      observe (fn [v] (when (= :next v) (deliver done @seen)))]
  (add-tap send-next)
  (add-tap observe)
  (tap> :first)
  (prn (deref done 5000 :timeout))
  (remove-tap observe))
(dotimes [i 2]
  (let [seen (atom []) done (promise)
        listener #(if (= % :stop) (deliver done @seen) (swap! seen conj %))]
    (add-tap listener)
    (let [jobs (mapv (fn [k] (future (dotimes [n 100] (tap> [k n])))) (range 4))]
      (run! deref jobs))
    (tap> :stop)
    (let [values (deref done 5000 [])]
      (when-not (and (= 400 (count values))
                     (every? (fn [k] (= (range 100) (map second (filter #(= (first %) k) values)))) (range 4)))
        (throw (ex-info "tap order" {:iteration i}))))
    (remove-tap listener)))
(prn :ok)
""", """nil nil nil
true :root
true true false
true
nil nil
[true true true true false false]
[:first]
:ok
""", "asynchronous taps, capacity, callback errors, reentrancy and per-sender order")

compare("""
(prn (pcalls) (pvalues))
(let [gate (promise)]
  (prn (vec (pvalues (deref gate 5000 :timeout) (do (deliver gate :ready) :second)))))
(prn (vec (pcalls (constantly nil) (fn [] false) (constantly :x))))
(prn (vec (take 4 (pmap + (range) (range 1 20)))))
(prn (try (let [values (pmap #(if (zero? %) :first (throw (ex-info "stop" {}))) [0 1])]
            [(first values) (try (second values) (catch Throwable e :caught))])
          (catch Throwable e :early)))
""", """() ()
[:ready :second]
[nil false :x]
[1 3 5 7]
:early
""", "parallel order, overlapping calls, infinite input and a short vector failure")

compare("""
(let [calls (atom 0) lock (atom :x) a (vector 1) b (vector 1)]
  (prn (locking (do (swap! calls inc) lock) (locking lock :nested)) @calls)
  (prn (locking a (deref (future (locking b :different)) 5000 :timeout)))
  (prn (try (locking nil :oops) (catch Throwable e :bad)))
  (prn (try (locking lock (throw (ex-info "boom" {}))) (catch Throwable e :caught))
       (deref (future (locking lock :released)) 5000 :timeout)))
""", """:nested 1
:different
:bad
:caught :released
""", "locking by identity, recursive acquisition and exception cleanup")

compare("""
(def a (atom 0 :validator even?))
(def seen (atom []))
(defn log-change [k r old new] (swap! seen conj [k (= a r) old new @r]))
(prn [(= a (add-watch a :k (fn [& args] (throw (ex-info "replaced" {})))))
      (= a (add-watch a :k log-change))
      (compare-and-set! a 4 2) (compare-and-set! a 0 2)
      (try (reset! a 3) (catch Throwable e :rejected))
      (reset-vals! a 2) (swap-vals! a + 2)
      (= a (remove-watch a :k)) (reset! a 6) @seen])
(add-watch a :once (fn [k ref old new] (remove-watch ref k) (reset! ref 10)))
(prn [(reset! a 8) @a])
(add-watch a nil (fn [_ _ _ v] (throw (ex-info "published" {:v v}))))
(prn [(try (swap! a + 2) (catch Throwable e (ex-data e))) @a])
""", """[true true false true :rejected [2 2] [2 4] true 6 [[:k true 0 2 2] [:k true 2 2 2] [:k true 2 4 4]]]
[8 10]
[{:v 12} 12]
""", "watch replacement, failed writes, reentrant removal and throwing callbacks")

compare("""
(def events (atom []))
(defn valid [v] (swap! events conj v) (when (even? v) :ok))
(def a (atom 2 :unknown 9 :meta {} :meta {:source :test} :validator valid))
(prn [(meta a) (= valid (get-validator a)) @events])
(prn [(try (set-validator! a odd?) (catch IllegalStateException e (ex-message e)))
      (= valid (get-validator a))
      (try (reset! a 3) (catch IllegalStateException e :invalid))
      (try (compare-and-set! a 99 5) (catch IllegalStateException e :invalid))
      (compare-and-set! a 99 4) @a @events])
(prn [(swap-vals! a + 2 4 6 8) (reset-vals! a 0)
      (set-validator! a nil) (get-validator a) (swap! a inc) @events])
(prn [(try (atom nil :meta []) (catch Throwable e :meta))
      (try (atom 0 :validator) (catch Throwable e :arity))
      (try (atom nil :validator identity) (catch IllegalStateException e :invalid))
      (meta (atom 1 :meta false)) (get-validator (atom 1 :validator false))])
(def b (atom 0 :validator #(or (zero? %) (throw (ex-info "boom" {:v %})))))
(prn [(try (swap! b inc) (catch clojure.lang.ExceptionInfo e (ex-data e))) @b])
""", """[{:source :test} true [2]]
["Invalid reference state" true :invalid :invalid false 2 [2 3 5 4]]
[[2 22] [22 0] nil nil 1 [2 3 5 4 22 0]]
[:meta :arity :invalid nil nil]
[{:v 1} 0]
""", "atom options, validation before publication, validator replacement and old/new values")

compare("""
(let [p (promise) q (promise) f (future :ready)]
  (prn [(ifn? p) (fn? p) (ifn? f) @f
        (= p (p nil)) @p (p :late) (deliver p :later) @p
        (= q (deliver q false)) (q 42) @q (deliver inc 7)]))
(let [p (promise)]
  (prn [(try (p) (catch Throwable e :arity))
        (try (p 1 2) (catch Throwable e :arity))
        (try (apply p [1]) (catch Throwable e :unsupported))
        (realized? p)]))
""", """[true false false :ready true nil nil nil nil true nil false 8]
[:arity :arity :unsupported false]
""", "direct promise calls share one delivery with deliver and reject invalid invocation")

compare("""
(def a (atom 0))
(def ^:dynamic *request* :root)
(def gate (promise))
(defn worker [n] (binding [*request* n] (future @gate (loop [i 0] (if (= i 1000) *request* (do (swap! a inc) (recur (inc i))))))))
(def workers (vec (map worker (range 4))))
(println [(deref gate 10 :timeout) (realized? gate)])
(deliver gate :start)
;;gc
(println (vec (map deref workers)))
(println [@a *request* (future? (first workers)) (realized? (first workers))])
(def failed (future (throw (ex-info "oops" {:n 42}))))
(println (try @failed (catch Exception e (ex-data (ex-cause e)))))
(def started (promise))
(def resume (promise))
(def count-calls (atom 0))
(def total (atom 0))
(def updates (atom []))
(add-watch total :history (fn [_ _ old new] (swap! updates conj [old new])))
(def slow (future
  (swap! total (fn [old]
                 (swap! count-calls inc)
                 (deliver started true)
                 @resume
                 (inc old)))))
@started
(swap! total + 41)
;;gc
(deliver resume true)
(println [@slow @total @count-calls @slow @updates])
(println [(compare-and-set! total 2 0) (compare-and-set! total 42 8) @total])
(println [(reset! total nil) @total (compare-and-set! total nil false) @total])
(def p (promise))
(deliver p nil)
(deliver p 42)
(println [(realized? p) @p])
(def calls (atom 0))
(def xs (lazy-seq (swap! calls inc) (list 42)))
(def readers (vec (map (fn [n] (future (first xs))) (range 8))))
(println [(vec (map deref readers)) @calls (realized? xs)])
""", """[:timeout false]
[0 1 2 3]
[4000 :root true true]
{:n 42}
[42 42 2 42 [[0 41] [41 42]]]
[false true 8]
[nil nil true false]
[true nil]
[[42 42 42 42 42 42 42 42] 1 true]
""", "atom contention, future errors, binding isolation and concurrent realization")

example = binary.parents[2] / "examples/clojure/histogram.clj"
compare(example.read_text(), "[[cedar 2] [fir 4] [pine 2]]\n", "concurrent histogram example")

compare("""
(def a (ref 0 :meta {:m :one} :validator even?))
(def b (ref :old))
(def log (atom []))
(add-watch a :w (fn [k r old new] (swap! log conj [old new @r @b])))
(dosync (ref-set a 1) (alter a inc) (ref-set b :new))
(prn [@a @b @log (meta a) (= even? (get-validator a))])
(prn (try (dosync (ref-set a 3) (ref-set b :bad)) (catch IllegalStateException e :bad)))
(dosync (ensure a))
(dosync (ref-set a 2))
(prn [@a @b @log])
(remove-watch a :w)
(add-watch a :second (fn [_ _ _ v] (dosync (ref-set b v))))
(dosync (ref-set a 4))
(prn [@a @b (try (ref 3 :validator even?) (catch IllegalStateException e :bad))])
""", """[2 :new [[0 2 2 :new]] {:m :one} true]
:bad
[2 :new [[0 2 2 :new] [2 2 2 :new]]]
[4 4 :bad]
""", "ref validation at commit and watches outside the completed transaction")

compare("""
(def left (ref 2000))
(def right (ref 0))
(defn transfer [] (dosync (alter left dec) (alter right inc)))
(defn many [n]
  (loop [i n]
    (if (= i 0) :ok (do (transfer) (recur (dec i))))))
(def jobs (vec (map (fn [n] (future (many 500))) (range 4))))
(def watcher (future (loop [i 500]
                       (if (= i 0) :consistent
                           (if (= 2000 (dosync (+ @left @right)))
                             (recur (dec i)) :mixed)))))
;;gc
(println @watcher)
(println (vec (map deref jobs)))
(println [@left @right])
(println (try (dosync (ref-set left -1) (dosync (ref-set right -1)) (throw (ex-info "abort" {})))
              (catch Exception e [@left @right])))
(println (try (alter left inc) (catch Exception e :outside)))
(def seen (promise))
(def resume (promise))
(def tries (atom 0))
(def changes (atom []))
(add-watch left :history (fn [_ _ old new] (swap! changes conj [old new])))
(def t1 (future (dosync (let [v @left] (swap! tries inc) (deliver seen true) @resume (ref-set left (inc v))))))
@seen
(dosync (ref-set left 41))
(deliver resume true)
(println [@t1 @left @tries @changes])
(println (dosync (ref-set left nil) [(ensure left) @left (dosync (ref-set left false)) @left]))
""", """:consistent
[:ok :ok :ok :ok]
[0 2000]
[0 2000]
:outside
[42 42 2 [[0 41] [41 42]]]
[nil nil false false]
""", "two-ref snapshots, rollback, contention and forced transaction retry")

compare("""
(def v (volatile! 1))
(def visits (volatile! 0))
(defn visit [] (vswap! visits inc) v)
(prn [(volatile? v) (volatile? (atom nil)) (identical? v v) (identical? v (volatile! 1))])
(prn [(vswap! (visit) + 2 3) @visits @v])
(prn [(try (vswap! v (fn [_] (throw (ex-info "no update" {}))))
           (catch Exception e :caught)) @v])
(prn [(vreset! v nil) @v (vreset! v false) @v])
(prn [(and nil (vswap! visits inc)) (or :ok (vswap! visits inc)) @visits])
(prn [(let [x (volatile! {:k 42})] (vswap! x :k))
      (let [x (volatile! 42)] @(future @x))])
""", """[true false true false]
[6 2 6]
[:caught 6]
[nil nil false false]
[nil :ok 2]
[42 42]
""", "volatile reads, macro evaluation order, exceptions and identity")

compare("""
(prn (macroexpand-1 '(delay 1 2)))
(def calls (atom 0))
(def entered (promise))
(def release-body (promise))
(def waiting (delay (swap! calls inc) (deliver entered true) @release-body false))
(prn [(delay? waiting) (realized? waiting) @calls (instance? clojure.lang.Delay waiting)])
(def readers (mapv (fn [_] (future @waiting)) (range 8)))
@entered
(prn [(realized? waiting) @calls])
;;gc
(deliver release-body true)
(prn [(mapv deref readers) (force waiting) (realized? waiting) @calls])
(def failed (delay (swap! calls inc) (throw (ex-info "boom" {:reason :test}))))
(defn read-error [] (try @failed (catch Throwable e e)))
(def failure (read-error))
;;gc
(prn [(identical? failure (read-error)) (ex-data failure) (realized? failed) @calls])
(prn [(let [delay inc] (delay 2)) (force (delay)) (force (delay nil))])
""", """(new clojure.lang.Delay (fn* [] 1 2))
[true false 0 true]
[false 1]
[[false false false false false false false false] false true 1]
[true {:reason :test} true 2]
[3 nil nil]
""", "delay expansion, concurrent forcing, cached exceptions and falsey results")

compare("""
(def started (promise))
(def gate (promise))
(def stopped (promise))
(def worker (future (try (deliver started true) @gate
                         (finally (deliver stopped :done)))))
@started
(prn [(future-done? worker) (future-cancelled? worker) (future-cancel worker)
      (future-cancel worker) (future-done? worker) (future-cancelled? worker)
      (realized? worker)])
(prn [(try @worker (catch Throwable e :cancelled))
      (try (deref worker 1 :timeout) (catch Throwable e :cancelled))
      (deref stopped 3000 :timeout)])
(deliver gate true)
(def completed (future false))
(prn [@completed (future-cancel completed) (future-done? completed)
      (future-cancelled? completed) @completed])
(prn [(try (future-cancel (promise)) (catch Throwable e :wrong))
      (try (future-cancelled? nil) (catch Throwable e :wrong))
      (try (future-done? true) (catch Throwable e :wrong))])
(defn race [_]
  (let [f (future 42)
        cancelled (future-cancel f)
        outcome (try @f (catch Throwable e :cancelled))]
    (and (future-done? f)
         (= (future-cancelled? f) cancelled)
         (= outcome (if cancelled :cancelled 42)))))
(prn (every? race (range 50)))
""", """[false false true false true true true]
[:cancelled :cancelled :done]
[false false true false false]
[:wrong :wrong :wrong]
true
""", "future cancellation, cleanup and racing completion")
