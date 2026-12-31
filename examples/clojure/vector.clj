(let [a [40] b (assoc a 0 (+ 2 (nth a 0)))]
  (println [(nth a 0) (nth b 0) (if [] :ok :bad)]))
