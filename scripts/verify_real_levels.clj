#!/usr/bin/env bb
;; Guard for scripts/run_playbook_tests.clj's `real-levels` set.
;; Reads the set out of the runner source (single source of truth), then
;; probes the shipped binary: every listed level must answer "Level N: OK"
;; and the binary must not be asked about levels that no longer exist.
;; Fails (exit 1) if the set and the binary disagree — the exact failure
;; mode of commit 38fcf5b, which deleted levels 49/50/52/53 while this set
;; still expected them.
(ns verify-real-levels
  (:require [clojure.java.shell :as sh]
            [clojure.string :as str]))

(def runner-file "scripts/run_playbook_tests.clj")

(defn read-set-from-source []
  (let [src (slurp runner-file)
        m  (re-find #"\(def real-levels #\{([^}]*)\}\)" src)]
    (when-not m
      (throw (ex-info "could not find (def real-levels #{...}) in runner" {})))
    (->> (str/split (second m) #"\s+")
         (remove str/blank?)
         (mapv parse-long))))

(defn level-ok? [n]
  (let [{:keys [out err exit]} (sh/sh "./gleamunison_escript" (str "level" n))]
    (and (zero? exit) (str/includes? (str out err) (str "Level " n ": OK")))))

(defn -main []
  (let [levels (read-set-from-source)
        bad    (remove level-ok? levels)]
    (println "Checking" (count levels) "levels against ./gleamunison_escript ...")
    (if (seq bad)
      (do (println "DISAGREEMENT — binary does not answer these listed levels:"
                   (pr-str (vec bad)))
          (System/exit 1))
      (println "OK — every level in real-levels is answered by the binary."))))

(when (= *file* (System/getProperty "babashka.file")) (-main))
