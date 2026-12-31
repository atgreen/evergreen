# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Exercise Clojure agent ordering, deferred sends and failure recovery."""
from clojure_reference import compare

compare("""
(def log (atom []))
(def rejected (promise))
(def worker (agent 0 :meta {:id 7} :validator even? :error-mode :fail
                   :error-handler (fn [_ e] (deliver rejected (ex-message e)))))
(add-watch worker :log (fn [k a old new]
                         (when (not= old new) (swap! log conj [k old new @a]))))
(send worker + 2)
(send worker inc)
(prn [(deref rejected 5000 :timeout) (meta worker) (= even? (get-validator worker))])
(loop [i 1000000]
  (when (and (nil? (agent-error worker)) (pos? i)) (recur (dec i))))
(prn [@worker @log (try (restart-agent worker 3) (catch IllegalStateException e :bad))
      (restart-agent worker 4)])
(send worker + 2)
(await worker)
(remove-watch worker :log)
(send worker + 2)
(await worker)
(prn [@worker @log (try (agent 1 :validator even?) (catch IllegalStateException e :bad))])
""", """["Invalid reference state" {:id 7} true]
[2 [[:log 0 2 2]] :bad 4]
[8 [[:log 0 2 2] [:log 4 6 6]] :bad]
""", "agent validator failures, restart values and watch removal")

compare("""
(def ^:dynamic *trace* :root)
(def a (agent []))
(def gate (promise))
(def entered (promise))
(binding [*trace* :first]
  (send-off a (fn [xs] (deliver entered true) @gate (conj xs *trace*))))
@entered
(binding [*trace* :second] (send a (fn [xs] (conj xs *trace*))))
(println [(await-for 10 a) @a])
;;gc
(deliver gate true)
(await a)
(println [@a *trace*])
(def total (agent 0))
(defn more [n]
  (loop [i n]
    (if (= i 0) :ok (do (send total inc) (recur (dec i))))))
(def senders (vec (map (fn [x] (future (more 100))) (range 4))))
(println (vec (map deref senders)))
(await total)
(println @total)
(def counts (agent []))
(def r (ref 0))
(def started (promise))
(def ready (promise))
(def job (future (dosync (let [n @r] (send counts conj n)
                          (deliver started true) @ready (alter r inc)))))
@started
(dosync (ref-set r 41))
(deliver ready true)
(println @job)
(try (dosync (send counts conj :aborted) (throw (ex-info "rollback" {})))
     (catch Exception e nil))
(await counts)
(println @counts)
(def receiver (agent []))
(send counts (fn [xs] (send receiver conj (= *agent* counts)) (conj xs :sent)))
(await counts)
(await receiver)
(println [@counts @receiver *agent*])
""", """[false []]
[[:first :second] :root]
[:ok :ok :ok :ok]
400
42
[41]
[[41 :sent] [true] nil]
""", "queued updates, conveyed bindings, nested sends and transactional delivery")

compare("""
(def caught (promise))
(def other (agent 0))
(def pause (promise))
(def boom (agent 40 :error-mode :fail :error-handler (fn [a e] (deliver caught (ex-data e)))))
(send boom (fn [x] @pause (send other inc) (throw (ex-info "no" {:old x}))))
(send boom inc)
;;gc
(deliver pause true)
(println @caught)
(loop [i 1000000]
  (if (agent-error boom) nil (if (= i 0) (throw (ex-info "timeout" {})) (recur (dec i)))))
(await other)
(println [@boom @other (ex-message (agent-error boom)) (error-mode boom)])
(println (try (send boom inc) :wrong (catch Exception e :failed)))
(restart-agent boom 41)
(await boom)
(println [@boom (agent-error boom)])
(def good (agent 20 :error-mode :continue))
(send good (fn [x] (throw (ex-info "bad" {}))))
(send good + 22)
(await good)
(println [@good (agent-error good)])
""", """{:old 40}
[40 0 no :fail]
:failed
[42 nil]
[42 nil]
""", "agent failure, discarded nested send, restart and continue mode")
