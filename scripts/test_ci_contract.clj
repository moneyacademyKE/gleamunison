#!/usr/bin/env bb
(ns test-ci-contract
  (:require [babashka.fs :as fs]
            [babashka.process :as process]
            [clojure.string :as str]))

(def root (str (fs/absolutize ".")))
(def test-workflow (slurp (str root "/.github/workflows/test.yml")))
(def publish-workflow (slurp (str root "/.github/workflows/publish.yml")))
(def failures (atom []))
(defn check [label value]
  (println (if value "PASS" "FAIL") label)
  (when-not value (swap! failures conj label)))

(defn git-tracked?
  "Is `path` tracked in the index? Fails loudly rather than returning a
  reassuring nil if git itself cannot answer."
  [path]
  (let [{:keys [exit out]} (process/sh {:dir root :continue true}
                                       "git" "ls-files" "--" path)]
    (when-not (zero? exit)
      (throw (ex-info "git ls-files failed" {:path path :exit exit})))
    (not (str/blank? out))))

(check "build-artifact-is-not-tracked"
       ;; gleamunison_escript is a build product of ./build_escript.sh. It was
       ;; tracked from v3.11.0 until 2026-12-06, so every clone ran a binary 17
       ;; versions behind the source and every build dirtied the tree.
       (not (git-tracked? "gleamunison_escript")))
(check "tracked-control-detects-a-tracked-file"
       ;; Control for the check above: if git-tracked? always returned false,
       ;; the untracked assertion would pass for the wrong reason.
       (git-tracked? "build_escript.sh"))

(check "test-workflow-diff-check-is-strict"
       (and (str/includes? test-workflow "git diff --check HEAD --")
            (not (str/includes? test-workflow "|| git diff --check"))))
(check "test-workflow-runs-lsp-stdio"
       (str/includes? test-workflow "scripts/test_lsp_stdio.clj"))
(doseq [command ["gleam test" "gleam format --check src test" "./build_escript.sh"
                "scripts/test_artifact.sh" "scripts/test_release_contract.clj"
                "scripts/run_playbook_tests.clj"]]
  (check (str "publish-runs-" command)
         (str/includes? publish-workflow command)))
(check "publish-is-last-side-effect"
       (< (.indexOf publish-workflow "scripts/run_playbook_tests.clj")
          (.indexOf publish-workflow "gleam publish --yes")))
(println "ci-contract:" (count @failures) "failures")
(when (seq @failures) (System/exit 1))
