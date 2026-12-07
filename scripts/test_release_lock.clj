#!/usr/bin/env bb
;; Does the release lock ever let go?
;;
;; The failure this exists to prevent is not "two releases overlapped" — that
;; would at least be visible. It is "one release was killed and every hourly
;; tick after it refused forever, with a one-line log nobody reads". So the
;; cases below are mostly about *releasing* a lock, not acquiring one.

(require '[release-lock :as lock])

(def failures (atom 0))
(def checks (atom 0))

(defn check [label expected actual]
  (swap! checks inc)
  (if (= expected actual)
    (println "PASS" label)
    (do (swap! failures inc)
        (println "FAIL" label "expected" (pr-str expected) "got" (pr-str actual)))))

(def now (java.time.Instant/parse "2026-12-07T12:00:00Z"))
(defn hours-ago [h] (str (.minus now (java.time.Duration/ofMinutes (long (* h 60))))))
(defn holder [pid ts] (format "%d %s" pid ts))

(def alive (constantly true))
(def dead (constantly false))

(defn st [text alive?]
  (lock/status text {:now now :alive? alive?}))

;; --- the three easy states -------------------------------------------------

(check "no lock is free"
       :free (:status (lock/status "" {:now now})))
(check "blank lock is free"
       :free (:status (lock/status "   " {:now now})))

(check "live pid, fresh lock is held"
       :held (:status (st (holder 4242 (hours-ago 0.1)) alive)))

(check "dead pid is stale even when the lock is brand new"
       :stale (:status (st (holder 4242 (hours-ago 0.1)) dead)))

;; The rule that was broken. A crash during a slow gate leaves a fresh lock and
;; no process; if age can outvote liveness, the cron is wedged until the age
;; window expires — and in the shipped bug it never expired at all.
(check "dead pid, 1.9h old, is still stale (liveness beats age)"
       :stale (:status (st (holder 4242 (hours-ago 1.9)) dead)))
(check "dead pid, 5h old, is stale"
       :stale (:status (st (holder 4242 (hours-ago 5)) dead)))

;; --- pid reuse -------------------------------------------------------------

(check "live pid past the stale threshold is presumed recycled"
       :stale (:status (st (holder 4242 (hours-ago 3)) alive)))
(check "live pid just inside the threshold is held"
       :held (:status (st (holder 4242 (hours-ago 1.99)) alive)))

;; --- unreadable locks ------------------------------------------------------

(check "garbage lock is stale, not a permanent veto"
       :stale (:status (st "not a holder" dead)))
(check "truncated lock (pid only) is stale"
       :stale (:status (st "4242" dead)))
(check "pid with an unparseable instant is stale"
       :stale (:status (st "4242 yesterday" dead)))

;; --- parsing ---------------------------------------------------------------

(check "parse-holder reads pid and instant"
       {:pid 4242 :started (java.time.Instant/parse "2026-12-07T09:30:00Z")}
       (lock/parse-holder "4242 2026-12-07T09:30:00Z"))
(check "parse-holder rejects a bare pid"
       nil (lock/parse-holder "4242"))
(check "parse-holder rejects an empty string"
       nil (lock/parse-holder ""))

;; --- real liveness probe, not /proc ---------------------------------------
;;
;; /proc does not exist on macOS, so the shipped check always answered "not
;; alive" there and the age fallback did all the work. Prove the replacement
;; answers for the running process and for a pid nobody owns.

(check "real probe: our own pid is alive"
       true (lock/pid-alive? (.pid (java.lang.ProcessHandle/current))))
(check "real probe: pid 999999 is not alive"
       false (lock/pid-alive? 999999))

;; --- the IO wrappers round-trip ------------------------------------------

(let [f (str (babashka.fs/create-temp-file {:prefix "lock" :suffix ".lock"}))]
  (babashka.fs/delete-if-exists f)
  (lock/take! f)
  (check "take! writes a lock our own probe calls held"
         :held (:status (lock/inspect f)))
  (lock/release! f)
  (check "release! leaves nothing behind"
         false (babashka.fs/exists? f)))

(println (format "\n%d checks, %d failures" @checks @failures))
(when (pos? @failures) (System/exit 1))
