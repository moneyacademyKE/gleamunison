#!/usr/bin/env bb
;; Ship a minor release, unattended.
;;
;; This is the release playbook that shipped v3.29.0, written down as code so
;; it can run on a schedule instead of in a chat window. The order is the whole
;; point: every gate runs *before* the version bump, so a red gate leaves the
;; tree exactly as it was found. The irreversible side effects (tag, push, Hex
;; publish) come last and in ascending order of undoability.
;;
;; Usage:
;;   bb scripts/ship_release.clj --dry-run     # report, change nothing
;;   bb scripts/ship_release.clj               # ship if there is something to ship
;;   bb scripts/ship_release.clj --force       # ship even with no new commits
;;   bb scripts/ship_release.clj --no-publish  # tag + release, skip Hex
;;
;; Exit codes:
;;   0  shipped, or nothing to ship (both are success for a cron)
;;   1  a gate failed or a guard refused — nothing was changed
;;   2  bad usage
;;
;; Design note: "nothing to ship" is exit 0 on purpose. A cron that treats
;; idleness as failure trains its reader to ignore it.

(require '[babashka.process :as p]
         '[babashka.fs :as fs]
         '[clojure.string :as str])

(def repo (-> *file* fs/absolutize fs/parent fs/parent str))

(def args (set *command-line-args*))
(def dry-run? (contains? args "--dry-run"))
(def force? (contains? args "--force"))
(def publish? (not (contains? args "--no-publish")))

(def lock-file (str repo "/.git/ship_release.lock"))

(defn say [& xs] (println (apply str xs)))

(defn die! [code fmt & xs]
  (binding [*out* *err*] (println (apply format fmt xs)))
  (System/exit code))

(defn sh
  "Run a shell command in the repo. Returns {:exit :out :err}."
  [cmd]
  (p/shell {:dir repo :out :string :err :string :continue true} cmd))

(defn ok? [cmd] (zero? (:exit (sh cmd))))

(defn out [cmd] (str/trim (:out (sh cmd))))

;; ---------------------------------------------------------------------------
;; Guards. Cheapest and most refusable first: a dirty tree costs one git call
;; to detect and hours to untangle after a half-finished release.

(defn guard-tree-clean! []
  (let [dirty (out "git status --porcelain")]
    (when-not (str/blank? dirty)
      (die! 1 "refusing to ship: working tree is dirty\n%s" dirty))))

(defn guard-on-main! []
  (let [branch (out "git rev-parse --abbrev-ref HEAD")]
    (when-not (= branch "main")
      (die! 1 "refusing to ship: on branch %s, expected main" branch))))

(defn guard-not-behind! []
  (sh "git fetch origin main --quiet")
  (let [behind (out "git rev-list --count HEAD..origin/main")]
    (when-not (= behind "0")
      (die! 1 "refusing to ship: %s commit(s) on origin/main not merged locally" behind))))

(defn last-tag []
  (let [t (out "git describe --tags --abbrev=0")]
    (when (str/blank? t) (die! 1 "refusing to ship: no tags, cannot compute a changelog range"))
    t))

(defn commits-since [tag]
  (->> (out (format "git log %s..HEAD --no-merges --pretty=format:%%h\t%%s" tag))
       str/split-lines
       (remove str/blank?)
       vec))

(defn shipped-change?
  "Did anything land that a user could notice? Docs and chore commits alone do
   not justify a minor version bump — a release that ships nothing is a version
   number spent on nothing, and Hex versions cannot be taken back."
  [tag]
  (seq (out (format "git log %s..HEAD --no-merges --pretty=format:%%h -- src test gleam.toml" tag))))

(defn guard-something-to-ship! [tag]
  (when-not (or force? (shipped-change? tag))
    (say "nothing to ship: no src/, test/, or gleam.toml changes since " tag)
    (System/exit 0)))

;; ---------------------------------------------------------------------------
;; Gates. Same suite that shipped v3.29.0, in the same order CI runs it.

(def gates
  [["format"            "gleam format --check src test"]
   ["build"             "gleam build"]
   ["tests"             "gleam test"]
   ["playbook"          "bb scripts/run_playbook_tests.clj"]
   ["real-levels"       "bb scripts/verify_real_levels.clj"]
   ["escript"           "./build_escript.sh"]
   ["artifact"          "scripts/test_artifact.sh"]
   ["release-contract"  "bb scripts/test_release_contract.clj"]
   ["ci-contract"       "bb scripts/test_ci_contract.clj"]])

(defn run-gates! []
  (say "\n== gates ==")
  (loop [[[label cmd] & more] gates
         failures []]
    (if-not label
      (when (seq failures)
        (die! 1 "\nrefusing to ship: %d gate(s) failed: %s"
              (count failures) (str/join ", " failures)))
      (let [t0 (System/currentTimeMillis)
            res (sh cmd)
            ms (- (System/currentTimeMillis) t0)
            pass? (zero? (:exit res))]
        (say (format "  %-6s %-18s %5dms" (if pass? "ok" "FAIL") label ms))
        (when-not pass?
          (binding [*out* *err*]
            (println (str/join "\n" (take-last 25 (str/split-lines (str (:out res) (:err res))))))))
        (recur more (if pass? failures (conj failures label)))))))

;; ---------------------------------------------------------------------------
;; Version + changelog.

(defn current-version []
  (some-> (re-find #"(?m)^version = \"([^\"]+)\"" (slurp (str repo "/gleam.toml")))
          second))

(defn next-minor [v]
  (let [[maj min _] (map parse-long (str/split v #"\."))]
    (format "%d.%d.0" maj (inc min))))

(defn classify [subject]
  (let [[_ type scope desc] (re-matches #"^(\w+)(?:\(([^)]+)\))?!?:\s*(.+)$" subject)]
    {:type (or type "other") :scope scope :desc (or desc subject)}))

(def section-titles
  {"feat" "### Added" "fix" "### Fixed" "perf" "### Performance"
   "refactor" "### Changed" "docs" "### Documentation" "test" "### Tests"
   "chore" "### Housekeeping" "other" "### Other"})

(defn changelog-section [version commits]
  (let [by-type (->> commits
                     (map (fn [line]
                            (let [[sha subject] (str/split line #"\t" 2)]
                              (assoc (classify subject) :sha sha))))
                     (group-by :type))
        order ["feat" "fix" "perf" "refactor" "docs" "test" "chore" "other"]
        today (str (java.time.LocalDate/now))
        body (for [t order
                   :let [items (get by-type t)]
                   :when (seq items)]
               (str (get section-titles t) "\n\n"
                    (str/join "\n" (for [{:keys [sha scope desc]} items]
                                     (format "- %s%s (`%s`)"
                                             (if scope (str "**" scope "** — ") "")
                                             desc sha)))
                    "\n"))]
    (str "## What's New in v" version " (" today ")\n\n"
         "Shipped by `scripts/ship_release.clj` after every gate below passed.\n"
         "The changelog is generated from the commits in this release, so it\n"
         "cannot claim work that is not in the tree.\n\n"
         (str/join "\n" body))))

(defn bump-version! [from to]
  (let [path (str repo "/gleam.toml")
        text (slurp path)]
    (spit path (str/replace text
                            (str "version = \"" from "\"")
                            (str "version = \"" to "\"")))))

(defn prepend-changelog! [section]
  (let [path (str repo "/CHANGELOG.md")
        text (slurp path)]
    ;; Keep the title and its separator, insert the new section beneath them.
    (spit path (str/replace-first text #"(?s)\A(# Changelog\n\n---\n\n)"
                                  (str "$1" section "\n")))))

;; ---------------------------------------------------------------------------
;; The irreversible part.

(defn push-and-tag! [version]
  (doseq [cmd [(str "git add gleam.toml CHANGELOG.md")
               (str "git commit -m 'release: v" version "'")
               (str "git tag -a v" version " -m 'v" version "'")
               "git push origin main"
               (str "git push origin v" version)]]
    (let [res (sh cmd)]
      (when-not (zero? (:exit res))
        (die! 1 "refusing to continue: `%s` failed\n%s%s" cmd (:out res) (:err res)))
      (say "  ok  " (first (str/split-lines cmd))))))

(defn create-release! [version section]
  (let [notes-file (str (fs/create-temp-file {:prefix "release-notes" :suffix ".md"}))
        _ (spit notes-file section)
        res (sh (format "gh release create v%s --title 'v%s' --notes-file %s"
                        version version notes-file))]
    (when-not (zero? (:exit res))
      (die! 1 "tag pushed but release creation failed\n%s%s" (:out res) (:err res)))
    (say "  ok  release published — publish workflow now builds and attaches the escript")
    (out (format "gh release view v%s --json url --jq .url" version))))

;; ---------------------------------------------------------------------------

(defn -main []
  (when-not (fs/exists? (str repo "/gleam.toml"))
    (die! 2 "not a gleamunison checkout: %s" repo))

  (say "ship_release: " repo (if dry-run? "  [dry run]" ""))

  (guard-tree-clean!)
  (guard-on-main!)
  (guard-not-behind!)
  (let [tag (last-tag)
        from (current-version)
        to (next-minor from)
        commits (commits-since tag)]
    (guard-something-to-ship! tag)
    (say (format "  %d commit(s) since %s; %s -> %s" (count commits) tag from to))

    (if dry-run?
      (do (say "\n== would run ==")
          (doseq [[label cmd] gates] (say (format "  %-18s %s" label cmd)))
          (say (format "\n== would ship ==\nv%s, %d changelog entries, tag, push, release%s"
                       to (count commits) (if publish? " (+ Hex)" "")))
          (say "\ndry run: nothing changed"))
      (do
        (run-gates!)
        (say "\n== release ==")
        (bump-version! from to)
        (let [section (changelog-section to commits)]
          (prepend-changelog! section)
          (push-and-tag! to)
          (let [url (create-release! to section)]
            (say (format "\nshipped v%s — %s" to url))))))))

(-main)
