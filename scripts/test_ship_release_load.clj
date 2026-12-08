#!/usr/bin/env bb
;; Can the release script be loaded without firing a release?
;;
;; `scripts/ship_release.clj` ends in a bare `(-main)`, so for its whole life the
;; only way to test it was to run it — and running it ships a release. That is
;; why 396 lines of version arithmetic, commit classification, and changelog
;; rendering had exactly zero unit tests, and why the one existing test has to
;; run the whole script as a subprocess and hope a guard stops it.
;;
;; The fix is a load seam: run `-main` only when the file is the script being
;; executed, never when it is load-file'd from somewhere else. Babashka makes
;; that decidable — `*file*` is the file being loaded, the `babashka.file`
;; system property is the script being run, and the two differ exactly in the
;; load case.
;;
;; This gate proves both halves:
;;   - the guarded script loads and exposes its pure functions (green), and
;;   - a copy with the guard stripped DOES reach `-main` (the control), so the
;;     first check cannot pass vacuously against a script that never would have
;;     run anyway.
;;
;; Both loads run with a planted lock. That is deliberate: if the guard ever
;; regresses, the run hits the lock and dies instead of shipping a release from
;; inside a test.
;;
;; Run: bb scripts/test_ship_release_load.clj

(ns test-ship-release-load
  (:require [babashka.fs :as fs]
            [babashka.process :as p]
            [clojure.string :as str]))

(def repo (-> *file* fs/absolutize fs/parent fs/parent str))
;; Overridable so the guard can be proven red against the pre-fix script:
;;   SHIP_RELEASE_SCRIPT=build/ship_old.clj bb scripts/test_ship_release_load.clj
(def script (or (System/getenv "SHIP_RELEASE_SCRIPT")
                (str repo "/scripts/ship_release.clj")))

(def failures (atom 0))

(defn check [name ok? detail]
  (if ok?
    (println "PASS" name)
    (do (swap! failures inc)
        (println "FAIL" name "—" detail))))

(def lock-dir (fs/create-temp-dir {:prefix "ship-load-lock"}))
(def lock-path (str lock-dir "/held.lock"))

(spit lock-path (format "%d %s" (.pid (java.lang.ProcessHandle/current))
                        (java.time.Instant/now)))

(defn run-host
  "Load `target` from a throwaway host script and return {:exit :out :err}.
  The host lives outside the repo so it can never be mistaken for the script."
  [target body]
  (let [host-dir (fs/create-temp-dir {:prefix "ship-load-host"})
        host (str host-dir "/host.clj")]
    (spit host (str "(load-file " (pr-str target) ")\n(println \"LOADED-OK\")\n" body "\n"))
    (let [res (p/shell {:dir repo :out :string :err :string :continue true
                        :extra-env {"SHIP_RELEASE_LOCK" lock-path}}
                       "bb" host)]
      (fs/delete-tree host-dir)
      {:exit (:exit res) :out (str (:out res)) :err (str (:err res))})))

;; --- 1-5: the guarded script loads, and its pure functions are reachable ----

(def guarded
  (run-host script
            (str "(println \"next-minor-3.31.0:\" (next-minor \"3.31.0\"))\n"
                 "(println \"next-minor-3.31.4:\" (next-minor \"3.31.4\"))\n"
                 "(println \"classify-scope:\" (pr-str (classify \"feat(store): add x\")))\n"
                 "(println \"classify-noscope:\" (pr-str (classify \"fix: repair y\")))")))

(def g-out (:out guarded))

(check "load-does-not-run-main"
       (and (zero? (:exit guarded)) (str/includes? g-out "LOADED-OK"))
       (format "exit=%s out=%s" (:exit guarded) (pr-str g-out)))

;; THE GUARD: loading must not attempt a release. If -main had run, the planted
;; lock would have made it refuse — so the absence of a refusal is the proof.
(check "load-does-not-attempt-a-release"
       (not (str/includes? g-out "refusing to ship"))
       (format "load reached the release guards: %s" (pr-str g-out)))

(check "next-minor-bumps-minor"
       (str/includes? g-out "next-minor-3.31.0: 3.32.0")
       (pr-str g-out))

(check "next-minor-resets-patch"
       (str/includes? g-out "next-minor-3.31.4: 3.32.0")
       (pr-str g-out))

(check "classify-reads-scope"
       (str/includes? g-out "classify-scope: {:type \"feat\", :scope \"store\", :desc \"add x\"}")
       (pr-str g-out))

(check "classify-handles-no-scope"
       (str/includes? g-out "classify-noscope: {:type \"fix\", :scope nil, :desc \"repair y\"}")
       (pr-str g-out))

;; --- 6: the control ----------------------------------------------------------
;; Strip the guard from a copy and load it. It must reach -main and die on the
;; planted lock. Without this, check 2 could pass because the script is inert.

(def stripped-path
  ;; build/ is gitignored, and two parents up from it is the repo root, so the
  ;; copy resolves `repo` correctly and exercises the real guard chain.
  (let [dir (str repo "/build")
        _ (fs/create-dirs dir)
        path (str dir "/ship_release_noguard.clj")
        text (slurp script)
        guard #"(?s)\(when \(= \(str \*file\*\).*?\n  \(-main\)\)\n"]
    (spit path (str/replace text guard "(-main)\n"))
    path))

(def stripped (run-host stripped-path ""))

(fs/delete-if-exists stripped-path)

(check "control-stripped-guard-does-reach-main"
       (and (not (zero? (:exit stripped)))
            (str/includes? (:out stripped) "refusing to ship"))
       (format "exit=%s out=%s" (:exit stripped) (pr-str (:out stripped))))

(fs/delete-tree lock-dir)

(println (format "\n7 checks, %d failed" @failures))
(System/exit (if (zero? @failures) 0 1))
