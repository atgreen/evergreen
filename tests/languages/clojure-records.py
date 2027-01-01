# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Compare persistent record identity and protocol methods with Clojure."""
import subprocess
from clojure_reference import binary, compare

compare("""
(definterface IMeasure
  (kind [^long x])
  (kind [^double x])
  (kind [^Object x]))
(deftype Measure []
  IMeasure
  (kind [_ ^long x] :long)
  (kind [_ ^double x] :double)
  (kind [_ ^Object x] :object))
(let [m (Measure.) l (long 1) d (double 2.0) a (num l) b (num d)]
  (prn [(.kind m l) (.kind m d) (.kind m a) (.kind m b)])
  (prn [(.kind m 10) (.kind m 2.5) (.kind m (int 3)) (.kind m "abc")
        (.kind m nil) (.kind m (identity 1)) (.kind m (num 1.5))]))
(defn invoke-kind [m x] (.kind m x))
(prn (invoke-kind (Measure.) 1) (invoke-kind (Measure.) 1.0))
(prn (instance? java.math.BigDecimal (num 1.0M)) (num nil))
(let [m (Measure.) l (long 1) d (double 2.0)]
 (prn ((fn [] [(.kind m l) (.kind m l) (.kind m d) (.kind m (num d))
               ((fn [] (.kind m d))) ((fn [l] (.kind m l)) l)])))
 (prn (let [long identity] ((fn [] (.kind m (long 1)))))))
(let [m (Measure.) l (long 1) d (double 2.0) x 42 y 3.0 n (identity 42)]
 (prn [(.kind m x) (.kind m y) (.kind m (+ l 1)) (.kind m (inc l))
       (.kind m (+ d 1)) (.kind m (+ n 1)) (.kind m (float 2)) (.kind m 1N) (.kind m (num 1))])
 (prn (let [long identity double identity] [(.kind m (long 1)) (.kind m (double 2.0))])))
(prn (let [m (proxy [IMeasure] [] (kind [x] (str x)))] [(.kind m (long 1)) (.kind m (double 1.5)) (.kind m "abc")]))
(definterface NumIface (run [^long x]) (run [^Object x]))
(prn (try (eval '(deftype Bad [] NumIface (run [_ v] :x))) :ok (catch Throwable e :bad)))
(prn (try (eval '(deftype Good [] NumIface (run [_ ^Object v] :x))) :ok (catch Throwable e :bad)))
(definterface Single (foo [^long x]))
(deftype SingleImpl [] Single (foo [_ x] x))
(prn (.foo (SingleImpl.) (int 7)))
(prn (try (.foo (SingleImpl.) "str") (catch Throwable e :error)))
(definterface MergeItems (pair [^long x ^Object y]) (pair [^Object x ^double y]) (pair [^Object x ^Object y]))
(deftype MergeImpl [] MergeItems
  (pair [_ ^long x ^Object y] [:left x y])
  (pair [_ ^Object x ^double y] [:right x y])
  (pair [_ ^Object x ^Object y] [:both x y]))
(let [m (MergeImpl.)]
  (prn [(.pair m 1 nil) (.pair m nil 2.5) (.pair m "abc" true) (.pair m (identity 1) (identity 2.5))]))
""", """[:long :double :object :object]
[:long :double :long :object :object :object :object]
:object :object
true nil
[:long :long :double :object :double :object]
:object
[:long :double :long :long :double :object :double :object :object]
[:object :object]
["1" "1.5" "abc"]
:bad
:ok
7
:error
[[:left 1 nil] [:right nil 2.5] [:both "abc" true] [:both 1 2.5]]
""", "interface parameter types, numeric boxing, lexical shadowing and ambiguous methods")

compare("""
(definterface Messenger (msg []) (append [x]) (id []) (miss []))
(definterface Options (pick []) (pick [x]))
(prn (class? Messenger) (nil? (resolve 'msg)))
(defn make-it [s]
  (proxy [Messenger Options] []
    (msg [] s)
    (append [x] (str s x))
    (id [] this)
    (pick ([] :none) ([x] x))))
(let [a (make-it "abc") b (make-it "xyz")]
  (prn (instance? Messenger a) (instance? Options a) (instance? Object a)
       (.msg a) (.append b 42) (identical? (.id a) a)
       (.pick a) (.pick b :value) (try (.miss a) (catch Throwable t :missing))))
(let [a (proxy [Exception Messenger] ["oops"] (msg [] :handled))]
  (prn (instance? Exception a) (instance? Messenger a) (ex-message a)
       (try (throw a) (catch Exception e [(.msg e) (identical? e a)]))))
(prn (try (.msg (proxy [Messenger] [] (msg [] (throw (ex-info "stop" {:n 42})))))
          (catch Exception e [(ex-message e) (:n (ex-data e))])))
""", """true true
true true true "abc" "xyz42" true :none :value :missing
true true "oops" [:handled true]
["stop" 42]
""", "proxy receivers, captured arguments, overloads, missing methods and exception identity")

compare("""
(definterface Greeting (hello [x]))
(deftype Greeter [prefix] Greeting (hello [_ name] (str prefix name)))
(defprotocol V (v [x]))
(defrecord G [a] Greeting (hello [_ b] [a b]) V (v [_] a))
(prn (.hello (Greeter. "Hi ") "Sam") (. (->G 12) hello 30) (v (->G 42)))
(let [s "Welcome " r (reify Greeting (hello [this x] (str s x)))]
  (prn (.hello r "Lin") (instance? Greeting r)))
(prn (class? (eval '(definterface Square (area [])))))
(prn (str (proxy [Object] [] (toString [] "native"))))
(prn (let [ex (ex-info "cause" {}) x (proxy [RuntimeException Greeting] ["reason" ex] (hello [x] x))]
       [(instance? RuntimeException x) (ex-message x) (identical? ex (ex-cause x))
        (try (throw x) (catch RuntimeException e (.hello e "caught")))]))
(definterface Missing (missing []))
(prn (try (.missing (proxy [Missing] []))
          (catch UnsupportedOperationException e :unsupported) (catch Throwable e :other)))
(prn (try (eval '(definterface Broken (bad [v]) (bad [v]))) :ok (catch Throwable e :duplicate)))
(prn (try (eval '(proxy [Missing] [] (missing [] :one) (missing [] :two))) :ok (catch Throwable e :duplicate)))
(prn (let [x (proxy [Missing] [] (missing [] 42))] (. x (missing))))
""", """"Hi Sam" [12 30] 42
"Welcome Lin" true
true
"native"
[true "reason" true "caught"]
:unsupported
:duplicate
:duplicate
42
""", "native interfaces on types, records, reify and proxies, dot syntax and errors")

compare("""
(defn build [v]
  (let [k (defrecord Parcel [weight])]
    (prn (class? k) (identical? k (class (->Parcel v))))
    (->Parcel v)))
(prn (boolean (resolve 'Parcel)) (boolean (resolve '->Parcel)) (bound? #'->Parcel) (bound? #'map->Parcel))
(prn (try (->Parcel 5) (catch Throwable e :unbound)))
(let [p (build 42) q (build 43)]
  (prn (identical? (class p) (class q)) (:weight p) (:weight q) (= p (map->Parcel {:weight 42})))
  (prn (try (empty p) (catch Throwable e :unsupported))))
(defn another [value]
  (deftype Unit [n])
  (let [u (->Unit value)] (prn (.-n u) (empty u) (= (class u) (class (->Unit 1))))))
(prn (boolean (resolve 'Parcel)) (instance? Parcel (->Parcel 1)))
(another 13)
(prn (bound? #'->Unit) (instance? Unit (Unit. 9)))
(defprotocol Track (read-it [obj]))
(defn make-obj [x]
  (defrecord Wrapped [v] Track (read-it [_] v))
  (->Wrapped x))
(prn (read-it (make-obj 42)))
(prn (try (eval '(defn wrap [x] (deftype Captured [] Track (read-it [_] x))))
          :ok (catch Throwable e :bad)))
""", """false true false false
:unbound
true true
true true
true 42 43 true
:unsupported
true true
13 nil true
true true
42
:bad
""", "nested types, constructor binding time, class identity and method scope")

compare("""
(def f (new Boolean "false"))
(def t (Boolean. "TRUE"))
(prn (mapv #(vector (boolean? %) (true? %) (false? %) (boolean %) (if % :yes :no) (not %)) [t f true false nil]))
(prn (= f false) (= false f) (= f t) (identical? f false) (identical? f (Boolean. "false")) (= f (Boolean. "false")))
(prn (get {true 1 false 0} f) (get {t :ok} true) (count (set [false f true t])) (compare t f) (compare false f))
(prn [(str t) (pr-str f) (format "%b %b" f t) (vec (boolean-array [f t])) (vec (boolean-array 2 f))])
(prn (instance? clojure.lang.Atom (atom nil)) (instance? Boolean f) (instance? java.lang.Boolean t))
(prn (new Boolean true) (new Boolean false) (Boolean. "TrUe") (Boolean. " true ") (Boolean. nil) (new java.lang.Boolean "yes"))
""", """[[true false false true :yes false] [true false false false :yes false] [true true false true :yes false] [true false true false :no true] [false false false false :no true]]
true true false false false true
0 :ok 2 1 0
["true" "false" "false true" [false true] [false false]]
true true true
true false true false false false
""", "Atom identity and constructed Boolean equality, truth, formatting and array storage")

compare("""
(def tags (atom (-> (make-hierarchy) (derive :leaf :tree) (derive :leaf :green))))
(defmulti choose "Choose a value" {:custom :ok} :kind :hierarchy tags :default :otherwise)
(defmethod choose :tree [{:keys [value]}] [:tree value])
(defmethod choose :green [_] :green)
(defmethod choose :otherwise [_] :unknown)
(prn [(fn? choose) (ifn? choose) (instance? clojure.lang.MultiFn choose) (:doc (meta #'choose)) (:custom (meta #'choose))])
(prn (try (choose {:kind :leaf}) (catch Throwable e :ambiguous)))
(prn (identical? choose (prefer-method choose :tree :green))
     (= {:tree #{:green}} (prefers choose))
     (choose {:kind :leaf :value 9}))
(prn (try (prefer-method choose :green :tree) (catch Throwable e :conflict)))
(prn (identical? choose (remove-method choose :tree)) (choose {:kind :leaf}))
(swap! tags underive :leaf :green)
(prn (choose {:kind :leaf}) (count (methods choose)))
(prn (defmulti choose (throw (ex-info "unexpected" {}))) (choose {:kind :green}))
(prn (identical? choose (remove-all-methods choose)) (methods choose) (prefers choose)
     (get-method choose :green) (try (choose {:kind :green}) (catch Throwable e :missing)))
""", """[false true true "Choose a value" :ok]
:ambiguous
true true [:tree 9]
:conflict
true :green
:unknown 2
nil :green
true {} {} nil :missing
""", "multimethod preferences, redefinition, removal and hierarchy changes")

compare("""
(ns demo.example-ns)
(defprotocol Tag (label [x]))
(defrecord Sample [v] Tag (label [x] :sample))
(deftype Extra [])
(extend-type Extra Tag (label [x] :extra))
(prn (contains? (parents Sample) demo.example_ns.Tag)
     (contains? (ancestors Sample) clojure.lang.Associative)
     (contains? (parents Sample) clojure.lang.Associative)
     (contains? (parents Sample) clojure.lang.IPersistentMap)
     (isa? Sample demo.example_ns.Tag)
     (isa? Extra demo.example_ns.Tag) (satisfies? Tag (->Extra)))
(prn (instance? demo.example_ns.Tag (->Sample 1))
     (instance? demo.example_ns.Tag (->Extra))
     (mapv associative? [(->Sample 1) (->Extra) {} [] #{} nil ""]))
(prn (mapv #(instance? clojure.lang.Associative %) [{} [] (->Sample nil) #{}]))
(prn (isa? demo.example_ns.Tag Object) (parents demo.example_ns.Tag)
     (isa? (derive (make-hierarchy) demo.example_ns.Tag :tagged) Sample :tagged))
""", """true true false true true false true
true false [true false true true false false false]
[true true true false]
true nil true
""", "protocol interfaces, external extensions and associative collection ancestry")

compare("""
(def h (-> (make-hierarchy) (derive :b :a) (derive :c :a) (derive :d :b) (derive :d :c)))
(prn (isa? h :d :a) (isa? h [:d :b] [:c :a]) (isa? h [:d] [:a :b]))
(prn (= #{:c :b} (parents h :d)) (= #{:a :b :c} (ancestors h :d)) (= #{:b :c :d} (descendants h :a)))
(let [h2 (underive h :d :c)]
 (prn (isa? h2 :d :a) (isa? h2 :d :c) (isa? (underive h2 :d :b) :d :a) (isa? h :d :c)))
(prn (mapv (fn [[x y]] (try (derive h x y) :ok (catch Throwable e :bad))) [[:d :a] [:d :c] [:a :d] [:b :b] [nil :a] [1 :a] ["x" :a] [:a String] [String :a] [:a "x"]]))
(prn (mapv (fn [f] (try (f) (catch Throwable e :bad))) [#(parents nil nil) #(descendants String) #(isa? String Object) #(isa? nil Object) #(isa? [String] [Object]) #(parents {} :a)]))
(prn (derive ::car ::vehicle) (isa? ::car ::vehicle) (underive ::car ::vehicle) (isa? ::car ::vehicle))
(let [h (derive (make-hierarchy) Number :numeric)]
  (prn (isa? h Long :numeric) (isa? h Long Number) (contains? (ancestors h Long) :numeric)
       (contains? (parents h Long) Number) (isa? h [Long :x] [:numeric :x])))
""", """true true false
true true true
true false false true
[:bad :ok :bad :bad :bad :bad :bad :bad :ok :bad]
[nil :bad true false true nil]
nil true nil false
true true true true true
""", "hierarchy updates, diamond paths, vectors, cycles and inherited tags")

compare("""
(ns demo)
(defrecord Point [x y])
(defrecord Other [x y])
(def p (->Point 20 22))
(def q (map->Point {:x 20 :y 22 :color :red}))
(def more (assoc p :z 7))
;;gc
(println p)
(println [(:x p) (get p :y) (count q) (:color q) (:z p) (:z more)])
(println [(record? p) (map? p) (ifn? p) (instance? Point p) (instance? Other p) (= (type p) Point)])
(println [(= (Point. 20 22) p) (= p (->Other 20 22)) (= p {:x 20 :y 22}) (= {:x 20 :y 22} p)])
(println [(get {p :ok} (map->Point {:y 22 :x 20})) (= p (dissoc more :z))])
(println [(record? (dissoc q :x)) (= (dissoc q :x) {:color :red :y 22})])
(println [(record? (assoc p :x 0)) (record? (conj p [:x 0])) (:y (map->Point {:x 99}))])
(println [(contains? (map->Point {}) :x) (get (meta (assoc (with-meta p {:hot 42}) :x 1)) :hot)])
(println (let [{:keys [x y]} p] (+ x y)))
(println [(type p) (class p) (seq q)])
(println [(meta (map->Point (with-meta {:x 1} {:a 2})))
          (meta (dissoc (with-meta p {:a 2}) :x))])
(def collision (assoc (assoc q "Aa" 1) "BB" 2))
(def smaller (dissoc collision "Aa" :color))
(println [(get smaller "Aa") (get smaller "BB") (get collision "Aa") (count smaller)])
(println [(class nil) (type nil) (instance? Object nil) (instance? Long 42) (instance? Number 42)])
(println [(= String (class "input")) (type (with-meta [] {:type :tag})) (= Boolean (class false))])
""", """#demo.Point{:x 20, :y 22}
[20 22 3 :red nil 7]
[true true false true false true]
[true false false false]
[:ok true]
[false true]
[true true nil]
[true 42]
42
[demo.Point demo.Point ([:x 20] [:y 22] [:color :red])]
[nil {:a 2}]
[nil 2 1 3]
[nil nil false true true]
[true :tag true]
""", "record factories, fields, type identity, metadata, collisions and persistent updates")

compare("""
(ns extended)
(defrecord Point [x y])
(let [p (Point. 1 2 {:k :v} {:z 3})]
  (prn [(meta p) (= p (map->Point {:x 1 :y 2 :z 3})) (get p :z)
        (= (Point. 1 2 nil nil) (->Point 1 2))
        (try (apply ->Point [1 2 nil nil]) (catch Throwable e :arity))]))
""", "[{:k :v} true 3 true :arity]\n", "extended record constructor and strict positional factory")

compare("""
(ns garden)
(defprotocol Measure "Two ways to measure."
  (amount [this] [this factor] "Optional scale")
  (describe [this]))
(defprotocol Shift (move [this dx]))
(defrecord Point [x y]
  Measure
  (amount [this] (+ x y))
  (amount [this factor] (* factor (amount this)))
  (describe [this] [:point (:x this) y])
  Shift
  (move [this dx] (assoc this :x (+ x dx))))
(defrecord Scalar [v])
(extend-type Scalar
  Measure
  (amount ([s] (:v s)) ([s k] (* (:v s) k)))
  (describe [s] [:scalar (:v s)]))
(def a (->Point 20 22))
(def b (->Scalar 21))
;;gc
(println [(amount a) (amount a 2) (amount b 2) (amount (move a 1)) (amount a)])
(println (map describe [a b]))
(println [(satisfies? Measure a) (satisfies? Measure b) (satisfies? Shift b) (extends? Measure Point)])
(println (try (move b 3) (catch Exception e :unsupported)))
(defprotocol Kind (kind [x]))
(extend-protocol Kind
  nil (kind [x] :nil)
  Number (kind [x] :number)
  String (kind [x] :text)
  Object (kind [x] :other))
(println (map kind [nil 42 "abc" [1] a]))
(defn run-kind [x] (kind x))
(extend-type Point Kind (kind [p] :point))
(println [(run-kind a) (run-kind b) (run-kind 0)])
(println [(satisfies? Kind 42) (extends? Kind Long) (extends? Kind Number)])
""", """[42 84 42 43 42]
([:point 20 22] [:scalar 21])
[true true false true]
:unsupported
(:nil :number :text :other :other)
[:point :other :number]
[true false true]
""", "multi-arity protocols, extension, inheritance and missing implementations")

compare("""
(ns nursery)
(defprotocol Counter (step [this n]) (reader [this]) (replace-value [this x]))
(defrecord Box [x]
  Counter
  (step [this n] (if (= n 0) (Box. (inc x)) (recur (dec n))))
  (reader [this] (fn [] x))
  (replace-value [this x] (->Box x)))
(def old (->Box 41))
(def a (reader (step old 10000)))
(def b (reader (replace-value old 7)))
;;gc
(println [(a) (b) (:x old)])
""", "[42 7 41]\n", "record field capture, shadowing, constructor references and recur")

compare("""
(ns storage)
(defprotocol ReadWrite
  (read-field [x]) (write-field [x v]) (snapshot [x]) (shadow [x value]))
(deftype Cell [label ^:volatile-mutable value]
  ReadWrite
  (read-field [_] value)
  (write-field [_ v] [value (set! value v) value])
  (snapshot [_] (fn [] value))
  (shadow [_ value] value))
(let [c (new Cell :cell 1) f (snapshot c)]
  (prn [(.-label c) (= c (->Cell :cell 1)) (map? c) (record? c)
        (write-field c 2) (read-field c) (f) (shadow c 8)
        (try (.-value c) (catch Throwable e :private))]))
(defprotocol Measurement (size [x]))
(deftype Box [n] Measurement (size [_] n))
(prn [(size (Box. 7))
      (try (eval '(deftype Frozen [n] Measurement (size [_] (set! n 0))))
           (catch Throwable e :immutable))
      (try (eval '(deftype Missing [] Measurement (other [_] 0)))
           (catch Throwable e :unknown))])
""", """[:cell false false false [1 2 2] 2 1 8 :private]
[7 :immutable :unknown]
""", "native type identity, field access, mutation, capture and validation")

compare("""
(ns late)
(defprotocol Label (label [x] [x k]))
(deftype Box [])
(deftype Other [])
(defn install [s]
  (extend-type Box Label (label ([x] s) ([x k] [s k]))))
(defn install-other [s]
  (extend-protocol Label Other (label [_] s) (label [_ k] [k s])))
(let [b (->Box) o (->Other)]
  (when false (install :unused))
  (prn [(satisfies? Label b) (install :a) (label b 4) (install :b) (label b)
        (satisfies? Label o) (install-other :x) (label o 5) (label b 6)]))
""", "[false nil [:a 4] nil :b false nil [5 :x] [:b 6]]\n",
        "runtime protocol extensions capture locals and update existing instances")

compare(r"""
(ns anonymous)
(defprotocol Msg (msg [x]))
(defn make-obj [s]
  (reify Msg (msg [this] [s (:k (meta this))])
         Object (toString [_] s)
         clojure.lang.Seqable (seq [_] (seq s))))
(let [a (make-obj "ab") b (make-obj "cd") m (with-meta a {:k 5})]
  ;;gc
  (prn [(msg a) (msg b) (msg m) (= (class a) (class b))
        (extends? Msg (class a)) (str m) (vec (seq m))]))
""", r"""[["ab" nil] ["cd" nil] ["ab" 5] true true "ab" [\a \b]]
""", "reify instances share a class and retain their own captures through metadata changes")

compare("""
(ns precedence)
(defprotocol Reader "Read one value."
  :extend-via-metadata true
  (fetch [x] "Read x."))
(defrecord Direct [] Reader (fetch [_] :direct))
(defrecord Extra [])
(extend-type Extra Reader (fetch [_] :external))
(defn tag [x] (with-meta x {`fetch (fn [_] :local)}))
(prn [(fetch (tag (->Direct))) (fetch (->Extra)) (fetch (tag (->Extra)))
      (fetch (tag [])) (satisfies? Reader (tag []))
      (:doc (meta #'Reader)) (:doc (meta #'fetch)) (ns-name (:ns (meta #'fetch)))
      (= (find-ns 'precedence) (:ns (meta #'Reader)))])
""", '[:direct :external :local :local false "Read one value." "Read x." precedence true]\n',
        "protocol dispatch precedence, docstrings and namespace identity")

bad = """(defprotocol Sized (size [x]))
(defrecord Bag [x] Sized (size [this] x))
(def b (->Bag 42))
(extend-type Bag Sized (size [x bad] bad))
(size b)
(defrecord Bag [x] Sized (size [this] missing))
(size b)
(defrecord Wrong [x x])
(defprotocol Empty (bad []))
(size (->Bag 21))
(defn broken [] (defrecord Unfinished [x]) missing)
[(resolve 'Unfinished) (resolve '->Unfinished) (resolve 'map->Unfinished)]
"""
for tier in ("t1", "t2", "auto"):
    p = subprocess.run([binary, "--tier", tier], input=bad, capture_output=True,
                       text=True, timeout=30)
    assert (p.returncode, p.stdout.splitlines()) == (0, [
        "Sized", "user.Bag", "#'user/b", "42", "42", "21", "[nil nil nil]"]), p
    assert p.stderr.count("<stdin>:") == 5, p
    for message in ("no matching signature", "unbound name missing", "duplicate field",
                    "requires a receiver"):
        assert message in p.stderr, p
    print(f"{tier}: record and protocol errors preserve earlier definitions")

example = binary.parents[2] / "examples/clojure/harvest.clj"
compare(example.read_text(), "42\n[40 50]\n", "harvest example")
