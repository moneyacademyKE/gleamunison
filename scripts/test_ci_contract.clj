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
(check "asset-detector-control-detects-a-present-string"
       ;; Control: if str/includes? were broken, the asset checks above would
       ;; all pass vacuously. This asserts the detector still detects.
       (str/includes? publish-workflow "gleam publish --yes"))
(println "ci-contract:" (count @failures) "failures")
(when (seq @failures) (System/exit 1))
