(require '[evergreen.net :as net])

(def limits {:timeout-ms 3000 :read-timeout-ms 3000 :write-timeout-ms 3000})

(defn send-line [socket text]
  (binding [*out* socket] (println text) (flush)))

(with-open [listener (net/listen 0)]
  (let [server (future
                 (with-open [peer (net/accept listener limits)]
                   (send-line peer (binding [*in* peer] (read-line)))))]
    (with-open [client (net/connect "127.0.0.1" (net/local-port listener) limits)]
      (send-line client "Hello, 🌲")
      (println (binding [*in* client] (read-line))))
    @server))
