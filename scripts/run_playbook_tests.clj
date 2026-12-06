#!/usr/bin/env bb
(ns run-playbook-tests
  (:require [babashka.fs :as fs]
            [babashka.process :as proc]
            [clojure.java.io :as io]
            [clojure.string :as str]))

;; Every level the shipped binary answers with "Level N: OK" — verified by
;; running ./gleamunison_escript levelN for each candidate on 2026-12-16.
;; Do not hand-add numbers here: levels 49/50/52/53 were deleted from the
;; runtime by 38fcf5b while this set still listed them, and the playbook gate
;; went red on a binary the unit tests passed. Derive, then paste, or run
;; scripts/verify_real_levels.clj to check the set against the binary.
(def real-levels #{21 22 23 24 25 31 32 33 34 38 41 47 48 51 54 55 70})
(def ignored-langs #{"bash" "sh" "erlang" "python" "http" "json" "xml" "html" "javascript" "js" "gleam"})

(declare balanced?)

(defn parse-code-block-cases [block-lines]
  (loop [ls block-lines cases [] buffer [] current-expr nil]
    (if (empty? ls)
      (let [next-cases (if current-expr (conj cases {:expr current-expr :expected nil}) cases)]
        (if (seq buffer) (conj next-cases {:expr (str/join "\n" buffer) :expected nil}) next-cases))
      (let [line (str/trim (first ls))]
        (cond
          (str/starts-with? line ";; Expected:")
          (let [exp-val (str/trim (str/replace line ";; Expected:" ""))
                expr (if (seq buffer) (str/join "\n" buffer) current-expr)]
            (recur (next ls) (if expr (conj cases {:expr expr :expected exp-val}) cases) [] nil))
          (or (str/starts-with? line ";") (str/blank? line))
          (recur (next ls) cases buffer current-expr)
          :else
          (let [new-buf (conj buffer (first ls)) joined (str/join "\n" new-buf)]
            (if (balanced? joined)
              (recur (next ls) (if current-expr (conj cases {:expr current-expr :expected nil}) cases) [] joined)
              (recur (next ls) cases new-buf current-expr))))))))

(defn parse-playbooks []
  (let [playbooks (sort (fs/glob "docs/playbook" "PLAYBOOK_DOGFOOD_*.md"))
        levels (atom {})]
    (doseq [pb playbooks]
      (let [lines (str/split-lines (slurp (str pb)))
            current-level (atom nil) in-code-block (atom false)
            code-block-lang (atom nil) current-code (atom [])]
        (doseq [line lines]
          (cond
            (str/starts-with? line "## Level ")
            (when-let [num (second (re-find #"## Level (\d+)" line))]
              (reset! current-level (int (Integer/parseInt num)))
              (swap! levels assoc @current-level []))
            (str/starts-with? line "```")
            (if @in-code-block
              (do
                (when (and @current-level (not-empty @current-code))
                  (let [cases (parse-code-block-cases @current-code)]
                    (when-not (contains? ignored-langs @code-block-lang)
                      (swap! levels update @current-level concat cases))))
                (reset! in-code-block false) (reset! code-block-lang nil) (reset! current-code []))
              (do
                (reset! in-code-block true) (reset! code-block-lang (str/replace line "```" ""))))
            @in-code-block (swap! current-code conj line)))))
    @levels))

(load-file "scripts/playbook_session.clj")
(load-file "scripts/playbook_policy.clj")

(defn run-real-level [n] (playbook-session/host-level n 15000))
(defn start-repl-session [] (playbook-session/start))
(defn eval-expr [session expr] (playbook-session/evaluate session expr))


(defn clean-value [v]
  (if-not v ""
    (let [v (str/replace (str/trim v) #"\s*:\s*.*$" "")]
      (cond
        (and (str/starts-with? v "<<\"") (str/ends-with? v "\">>")) (subs v 3 (- (count v) 3))
        (and (str/starts-with? v "\"") (str/ends-with? v "\"")) (subs v 1 (- (count v) 1))
        :else v))))

(defn verify-result [output expected]
  (let [o-val (clean-value output) e-val (clean-value expected)]
    (if (and (not (str/blank? o-val)) (not (str/blank? e-val))
             (or (str/includes? o-val e-val) (str/includes? e-val o-val)))
      {:status :pass}
      {:status :fail :reason (str "Mismatch: Expected '" e-val "', got '" o-val "'") :expected e-val :actual o-val})))

(defn balanced? [s]
  (zero? (loop [chars (seq s) depth 0 in-str false]
           (if (empty? chars) depth
             (let [c (first chars)]
               (cond
                 (= c \") (recur (next chars) depth (not in-str))
                 in-str (recur (next chars) depth true)
                 (= c \() (recur (next chars) (inc depth) false)
                 (= c \)) (recur (next chars) (dec depth) false)
                 :else (recur (next chars) depth false)))))))

(defn define-expr? [expr] (str/starts-with? (str/trim expr) "(define "))

(defn expected-define-output [expr]
  (let [parts (str/split (str/replace (str/trim expr) #"^\(define\s+" "") #"\s+")]
    (str (first parts) " defined.")))

(defn run-repl-level [session n test-cases]
  (loop [cases test-cases]
    (if (empty? cases) {:status :pass}
      (let [{:keys [expr expected]} (first cases)]
        (cond
          (or (str/includes? expr "read_line") (str/includes? expr "spawn") (str/includes? expr "recv")
              (str/includes? expr "(do Console") (str/includes? expr "(do State")
              (= (str/trim expr) "exit") (= (str/trim expr) "quit"))
          {:status :skipped :reason "interactive/effectful example needs a dedicated harness" :expr expr}
          (not (balanced? expr)) {:status :skipped :reason "incomplete syntax example" :expr expr}
          :else
          (let [evaluation (eval-expr session expr)]
            (if (not= :ok (:status evaluation)) (assoc evaluation :expr expr)
              (let [outputs (:outputs evaluation)
                    res-line (str/join "\n" (remove #(or (str/starts-with? % "gleamunison>") (str/starts-with? % "...")) outputs))
                    exp-val (if (define-expr? expr) (expected-define-output expr) expected)
                    res (if exp-val (verify-result res-line exp-val) {:status :pass})]
                (if (= (:status res) :pass) (recur (next cases))
                  {:status :fail :reason (:reason res) :expr expr :outputs outputs :expected exp-val})))))))))

(defn selected-levels
  "Every parsed level by default. The previous fixed (range 1 1001) ceiling
   silently skipped every level above it; an explicit comma-separated list
   still overrides."
  [levels]
  (if-let [arg (first (remove #{"--strict"} *command-line-args*))]
    (mapv parse-long (str/split arg #","))
    (sort (keys levels))))

(defn -main []
  (println "=== Playbook Conformance Test Runner (strict) ===")
  (let [levels (parse-playbooks) policy (playbook-policy/read-policy) session (atom nil)
        summary (atom {:passed 0 :failed 0 :skipped 0 :timed-out 0 :excluded 0})]
    (try
      (doseq [n (selected-levels levels)]
        (when (and (contains? #{71 101} n) @session)
          (let [stopped (playbook-session/stop @session)]
            (when-not (= :pass (:status stopped))
              (throw (ex-info "REPL reset failed" stopped))))
          (reset! session nil))
        (let [cases (get levels n)
              res (cond
                    (contains? real-levels n) (run-real-level n)
                    (seq cases) (do
                                  (when-not @session (reset! session (start-repl-session)))
                                  (run-repl-level @session n cases))
                    :else {:status :skipped :reason "no executable cases"})
              res (playbook-policy/disposition policy n cases res)
              field (case (:status res) :pass :passed :timeout :timed-out :skipped :skipped :excluded :excluded :failed)]
          (swap! summary update field inc)
          (println "Level" n (pr-str res))
          (flush)
          (when (= :timeout (:status res))
            (when @session (playbook-session/stop @session))
            (reset! session nil))))
      (catch Exception e
        (swap! summary update :failed inc)
        (println "Runner exception:" (ex-message e)))
      (finally
        ;; Emit provisional counts before cleanup; cleanup is checked, never
        ;; an unchecked destroy that turns a crash into a green shell status.
        (println "=== Evaluation summary before cleanup ===" (pr-str @summary))
        (when @session
          (let [stopped (playbook-session/stop @session)]
            (when-not (= :pass (:status stopped))
              (swap! summary update :failed inc)
              (println "Session shutdown failed:" (pr-str stopped)))))))
    (println "=== Final summary ===" (pr-str @summary))
    (when (pos? (+ (:failed @summary) (:skipped @summary) (:timed-out @summary)))
      (System/exit 1))))

(when (= *file* (System/getProperty "babashka.file")) (-main))
