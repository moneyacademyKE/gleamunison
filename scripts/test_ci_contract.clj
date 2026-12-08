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

;; --- Release assets must come from the machine that proved them ------------
;; Until v3.29.0 the escript on the release page was built on the maintainer's
;; laptop and uploaded by hand. CI published the Hex package but never the
;; binary, so the tag and its artifact had different provenance: the artifact
;; was the one thing on the release no gate had ever seen.
(check "publish-attaches-escript-to-release"
       (and (str/includes? publish-workflow "gh release upload")
            (str/includes? publish-workflow "gleamunison_escript")))
(check "publish-attaches-checksum-beside-escript"
       (str/includes? publish-workflow "gleamunison_escript.sha256"))
(check "publish-upload-is-idempotent"
       ;; --clobber lets a re-run repair a release whose first upload failed.
       ;; Without it the second attempt dies on "already exists" and the only
       ;; recovery is deleting the asset by hand.
       (str/includes? publish-workflow "--clobber"))
(check "publish-has-contents-write-permission"
       ;; gh release upload writes to the release. On a hardened repo the token
       ;; is read-only, and the upload fails *after* Hex is already public.
       (str/includes? publish-workflow "contents: write"))
(check "publish-uploads-assets-before-hex"
       ;; Assets can be re-uploaded; a published Hex version cannot be
       ;; un-published. The reversible side effect goes first so a failure
       ;; leaves a re-runnable release rather than a naked package.
       (< (.indexOf publish-workflow "gh release upload")
          (.indexOf publish-workflow "gleam publish --yes")))
(check "publish-refuses-a-tag-artifact-mismatch"
       ;; The escript embeds its version. If the tag and the binary disagree,
       ;; the release page advertises a build nobody verified.
       (and (str/includes? publish-workflow "gleamunison_escript version")
            (str/includes? publish-workflow "escript reports")))
;; --- Matrix shape: macOS is the scarce runner -------------------------------
;; The release cron pushes hourly, and every push schedules the whole matrix.
;; Runs 47862080307 and 47907428157 each lost macOS jobs that queued for exactly
;; 15:00 and were cancelled with runner_id 0 — the job never got a machine, so
;; zero steps ran and the workflow still went red on a commit nobody changed.
;; Fanning macOS across all three OTPs triples that pressure for coverage Linux
;; already carries. One macOS lane on the release OTP, three Linux lanes.
(defn matrix-entries
  "Pair each `- os:` include entry with the `otp:` on the following line.
  Returns [] for a product matrix (`os: [...]`), which is the point: the
  assertions below must not pass vacuously against the old shape."
  [workflow]
  (let [lines (str/split-lines workflow)]
    (->> (map-indexed vector lines)
         (keep (fn [[i line]]
                 (when-let [[_ os] (re-find #"^\s*-\s*os:\s*\"?([a-z-]+)\"?" line)]
                   (when-let [[_ otp] (re-find #"otp:\s*\"?([0-9]+)\"?"
                                               (get lines (inc i) ""))]
                     {:os os :otp otp}))))
         vec)))

(def matrix (matrix-entries test-workflow))

(check "test-workflow-matrix-is-explicit-include-entries"
       (and (str/includes? test-workflow "include:") (seq matrix)))
(check "matrix-parser-control-sees-macos"
       ;; Control: a parser that returned [] would satisfy "at most one macOS
       ;; lane" trivially. Assert it sees a macOS entry at all.
       (contains? (set (map :os matrix)) "macos-latest"))
(check "test-workflow-macos-fanout-is-bounded"
       (<= (count (filter #(= "macos-latest" (:os %)) matrix)) 1))
(check "test-workflow-ubuntu-covers-every-supported-otp"
       (= #{"27" "28" "29"}
          (set (keep #(when (= "ubuntu-latest" (:os %)) (:otp %)) matrix))))
(check "test-workflow-macos-runs-the-release-otp"
       (= ["29"] (keep #(when (= "macos-latest" (:os %)) (:otp %)) matrix)))

(check "asset-detector-control-detects-a-present-string"
       ;; Control: if str/includes? were broken, the asset checks above would
       ;; all pass vacuously. This asserts the detector still detects.
       (str/includes? publish-workflow "gleam publish --yes"))

;; --- battery list parity (bk-f68f) ------------------------------------------
;; The workflow comment names verify_production_boundaries.clj as "the owner of
;; the full battery list" and orders humans to "keep the two lists in step".
;; That comment was the only governor, and it was already wrong twice:
;; test_lsp_stdio.clj ran in CI but was absent from the owner list, and
;; test_verification_contract.clj ran in neither. A comment cannot enforce
;; anything, so this asserts the parity mechanically, in both directions.
(def boundaries-script
  (slurp (str root "/scripts/verify_production_boundaries.clj")))

(defn batteries-on
  "Batteries named on the lines selected by pred, as bare script basenames."
  [lines pred]
  (->> lines
       (filter pred)
       (mapcat #(re-seq #"scripts/(test_[a-z0-9_]+\.(?:clj|sh))" %))
       (map second)
       set))

(def gate-batteries-job
  ;; Bound at the next top-level job key rather than at end of file: a job added
  ;; after this one must not be silently folded into the parity scan.
  (or (second (re-find #"(?ms)^  gate-batteries:\n(.*?)(?=^  [a-z][a-z0-9-]*:\s*$|\z)"
                       test-workflow))
      ""))

(def ci-batteries
  (batteries-on (str/split-lines gate-batteries-job) #(re-find #"^\s+run:" %)))

(def owner-batteries
  (batteries-on (str/split-lines boundaries-script) #(str/includes? % "(run-gate")))

;; Deliberate exceptions, each with a reason. A battery present in one list and
;; not the other must be named here; otherwise the two lists have drifted.
(def ci-only-batteries
  "CI batteries deliberately absent from the owner gate list. Empty: every
  battery the PR job runs is also a local gate."
  #{})

(def owner-only-batteries
  "Owner-list gates deliberately absent from the CI gate-batteries job. These
  need a built escript or are release-time only; the job comment says it runs
  the ones the other jobs do not cover."
  #{"test_artifact.sh" "test_release_contract.clj" "test_upgrade_rollback.clj"})

(check "battery-parity-control-sees-both-lists-non-empty"
       (and (seq ci-batteries) (seq owner-batteries)))
(check "battery-parity-every-ci-battery-is-an-owner-gate"
       (empty? (remove #(or (contains? owner-batteries %)
                            (contains? ci-only-batteries %))
                       ci-batteries)))
(check "battery-parity-every-owner-gate-is-in-ci-or-allowlisted"
       (empty? (remove #(or (contains? ci-batteries %)
                            (contains? owner-only-batteries %))
                       owner-batteries)))

(println "ci-contract:" (count @failures) "failures")
(when (seq @failures) (System/exit 1))
