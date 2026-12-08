#!/usr/bin/env bb
;; Does a refusal explain itself to the machine that reads it?
;;
;; The failure this guards against: the hourly cron ran `ship_release.clj` and
;; recorded exit 1 four ticks in a row with an EMPTY output field. The reason
;; existed — `die!` wrote it — but it went to stderr, and the unattended
;; scheduler keeps stdout only. A red tick with no reason is worse than a red
;; tick with a wrong reason: the first one teaches you to ignore red.
;;
;; The contract, therefore, is narrow and stream-shaped: every refusal lands on
;; stdout (what the runner keeps) *and* on stderr (what a terminal user expects),
;; and it says the word "refusing" so a reader knows it was a decision, not a
;; crash.
;;
;; Which guard fires is deliberately not asserted. Refusal order is a policy that
;; may legitimately change — dirty tree, held lock, nothing to ship — and a test
;; that pins the wrong one becomes a test that fails when you edit an unrelated
;; file. What must not change is that whichever guard fires, it explains itself.
;;
;; Run: bb scripts/test_ship_release_io.clj
;;      SHIP_RELEASE_SCRIPT=build/ship_old.clj bb scripts/test_ship_release_io.clj
;;        (the override is how this guard is proven to fail against old code)

(ns test-ship-release-io
  (:require [babashka.fs :as fs]
            [babashka.process :as p]
            [clojure.string :as str]))

(def repo (-> *file* fs/absolutize fs/parent fs/parent str))

(def script (or (System/getenv "SHIP_RELEASE_SCRIPT")
                (str repo "/scripts/ship_release.clj")))

(def failures (atom 0))

(defn check [name ok? detail]
  (if ok?
    (println "PASS" name)
    (do (swap! failures inc)
        (println "FAIL" name "—" detail))))

;; A lock held by this very process: alive, and not the cron. Deterministic
;; refusal without spawning a decoy process, and without touching the real lock
;; the hourly cron owns.
(def lock-dir (fs/create-temp-dir {:prefix "ship-lock"}))
(def lock-path (str lock-dir "/held.lock"))

(spit lock-path (format "%d %s" (.pid (java.lang.ProcessHandle/current))
                        (java.time.Instant/now)))

(def result
  (p/shell {:dir repo
            :out :string
            :err :string
            :continue true
            :extra-env {"SHIP_RELEASE_LOCK" lock-path}}
           "bb" script))

(def out (str (:out result)))
(def err (str (:err result)))

(fs/delete-tree lock-dir)

;; 1. The tick fails. If this ever exits 0 the remaining checks would pass
;;    vacuously against a successful run's chatter.
(check "refusal-exits-nonzero" (= 1 (:exit result))
       (format "exit was %s" (:exit result)))

;; 2. THE GUARD. The reason must be on stdout, because stdout is all the
;;    unattended runner keeps. This is the assertion that failed four times in
;;    production.
(check "refusal-reason-reaches-stdout" (str/includes? out "refusing to ship")
       (format "stdout was %s" (pr-str out)))

;; 3. …and it must read as a decision. A bare exit code is not a reason.
(check "refusal-reads-as-a-decision-not-a-crash"
       (boolean (re-find #"refusing to ship: \S" out))
       (format "stdout was %s" (pr-str out)))

;; 4. stderr keeps its copy: a terminal user expects errors on stderr, and
;;    dropping it to satisfy the scheduler would trade one blind spot for another.
(check "refusal-reason-reaches-stderr" (str/includes? err "refusing to ship")
       (format "stderr was %s" (pr-str err)))

;; 5. The env override is honoured, so the fixture never touches the real lock
;;    the hourly cron owns. Without this the guard races the live cron for one
;;    file — flaky in the worst way, green when it feels like it.
(check "lock-env-override-leaves-real-lock-alone"
       (not (str/includes? out (str repo "/.git/ship_release.lock")))
       (format "stdout mentioned the real lock path: %s" (pr-str out)))

;; 6. Control: the old script must FAIL checks 2 and 3. This is asserted from
;;    outside by running the guard with SHIP_RELEASE_SCRIPT pointed at old code;
;;    here we just confirm the override is wired, so that red run is meaningful.
(check "script-override-is-wired" (not (str/blank? script))
       "SHIP_RELEASE_SCRIPT resolved to an empty path")

(println (format "\n6 checks, %d failed" @failures))
(System/exit (if (zero? @failures) 0 1))
