#!/usr/bin/env bb
;; Ship a minor release, unattended.
;;
;; This is the release playbook that shipped v3.29.0, written down as code so it
;; can run on a schedule instead of in a chat window. The order is the point:
;;
;;   guards -> gates -> bump -> changelog -> commit -> tag -> push -> release
;;
;; Every step before "commit" is reversible. The irreversible tail only runs
;; once every gate is green, and each irreversible command is followed by an
;; exit-code check that stops the run dead rather than continuing into a
;; half-published state.
;;
;; Design notes worth arguing about:
;;
;; - "Nothing to ship" is exit 0, not an error. A cron that treats an idle tick
;;   as a failure trains you to ignore its output, which is how real failures
;;   get missed. Nothing to ship is the normal case for an hourly tick.
;; - The changelog is generated from the commits in the release range, so it
;;   cannot claim work that is not in the tree.
;; - Hex publishing is left to .github/workflows/publish.yml, which fires on
;;   `release: published`. That means the published package and the attached
;;   escript come from CI, not from whatever laptop ran this script.
;;
;; Usage:
;;   bb scripts/ship_release.clj                ship it
;;   bb scripts/ship_release.clj --dry-run      print the plan, change nothing
;;   bb scripts/ship_release.clj --force        ship even with no src/test changes

(require '[babashka.fs :as fs]
         '[babashka.process :as p]
         '[clojure.string :as str]
         '[release-lock :as lock])

(def repo (-> *file* fs/absolutize fs/parent fs/parent str))

(def args (set *command-line-args*))
(def dry-run? (contains? args "--dry-run"))
(def force? (contains? args "--force"))
(def verbose? (contains? args "--verbose"))

;; A release lock, so an hourly cron cannot overlap itself. Two concurrent runs
;; would bump the same version twice and lose one changelog section. The lock
;; lives in .git/ (never committable) and records PID + start time, so a stale
;; lock is legible instead of mysterious.
;;
;; Deciding whether the holder is *still alive* is the whole job, and it used to
;; be wrong: the probe read /proc, which does not exist on macOS, so on the
;; machine that actually runs the cron every lock looked dead and only the
;; two-hour timestamp kept a killed run from being trampled. Worse in the other
;; direction — the comment claimed a recent timestamp was "the best liveness
;; evidence available" when ProcessHandle answers the question portably. The
;; decision now lives in scripts/release_lock.clj, where it is a pure function
;; with a test that fails when the probe is faked out.
;; The path is overridable so a test can plant a lock without racing the real
;; hourly cron for the one lock file it owns.
(def lock-file (or (System/getenv "SHIP_RELEASE_LOCK")
                   (str repo "/.git/ship_release.lock")))

(defn say [& xs] (println (apply str xs)))

(defn die! [code fmt & xs]
  ;; Say it on *both* streams, stdout first. The unattended scheduler that runs
  ;; this keeps stdout only, so a reason written solely to stderr is a reason
  ;; nobody reads: four consecutive hourly ticks recorded exit 1 with an empty
  ;; explanation. stderr stays because a human at a terminal expects errors there.
  (let [msg (apply format fmt xs)]
    (say "ship_release: " msg)
    (binding [*out* *err*] (println msg)))
  (System/exit code))

(defn sh
  "Run a shell command in the repo. Returns {:exit :out :err}."
  [cmd]
  (p/shell {:dir repo :out :string :err :string :continue true} cmd))

(defn out [cmd] (str/trim (:out (sh cmd))))

(defn acquire-lock! []
  (let [holder (try (str/trim (slurp lock-file)) (catch Exception _ ""))
        {:keys [status]} (lock/status holder)]
    (when (= :held status)
      (die! 1 "refusing to ship: another release holds %s (%s)" lock-file holder)))
  (spit lock-file (format "%d %s" (.pid (java.lang.ProcessHandle/current))
                          (java.time.Instant/now))))

(defn release-lock! [] (fs/delete-if-exists lock-file))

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
  ;; A checkout with no upstream (a bare clone, a detached CI checkout) would
  ;; otherwise report an empty commit count and print "refusing to ship: 
  ;; commit(s) on origin/main" — a refusal with no number in it. Say the real
  ;; reason instead: the guard is advisory when there is nothing to compare to.
  (when (zero? (:exit (sh "git rev-parse --verify --quiet origin/main")))
    (sh "git fetch origin main --quiet")
    (let [behind (out "git rev-list --count HEAD..origin/main")]
      (when-not (= behind "0")
        (die! 1 "refusing to ship: %s commit(s) on origin/main not merged locally"
              behind)))))

(defn last-tag []
  (let [t (out "git describe --tags --abbrev=0")]
    (when (str/blank? t)
      (die! 1 "refusing to ship: no tags, cannot compute a changelog range"))
    t))

(defn commits-since [tag]
  ;; %x09 is git's own tab escape. A literal \t here survives into the shell
  ;; tokenizer as a bare `t`, which silently corrupts the format string and
  ;; yields an empty changelog. The rehearsal caught exactly that: five commits
  ;; in range, "0 commit(s) since v3.29.0".
  (->> (out (format "git log %s..HEAD --no-merges --pretty=format:%%h%%x09%%s" tag))
       str/split-lines
       (remove str/blank?)
       vec))

(defn shipped-change?
  "Did anything land that a user could notice? Docs and chore commits alone do
   not justify a minor version bump — a release that ships nothing spends a
   version number on nothing, and Hex versions cannot be taken back."
  [tag]
  (seq (out (format "git log %s..HEAD --no-merges --pretty=format:%%h -- src test gleam.toml"
                    tag))))

(defn guard-something-to-ship! [tag]
  (when-not (or force? (shipped-change? tag))
    ;; Silence on an idle tick is the point: this runs hourly, and a cron that
    ;; announces "nothing happened" every hour trains you to ignore it. Say
    ;; nothing, exit 0, leave no trace — --verbose is for a human asking.
    (when verbose?
      (say (str "nothing to ship: no src/, test/, or gleam.toml changes since "
                tag " — idle tick")))
    (System/exit 0)))

;; ---------------------------------------------------------------------------
;; Gates. The same suite that shipped v3.29.0, in the order CI runs it.
;;
;; Order is load-bearing, twice over:
;;  - `escript` builds the binary that `real-levels` and `artifact` then probe.
;;    In the maintainer's checkout that binary already exists (it is gitignored),
;;    so a wrong order passes there and fails on every fresh clone. The
;;    rehearsal — which clones — put `real-levels` ahead of `escript` and died
;;    on a missing file. Order the table for the clone, not for the laptop.
;;  - Shell scripts go through `bash` on purpose: `scripts/test_artifact.sh` is
;;    committed mode 644, so a bare invocation is "Permission denied" on a
;;    fresh clone. A gate should not depend on mode bits.

(def gates
  [["format"           "gleam format --check src test"]
   ["build"            "gleam build"]
   ["escript"          "bash ./build_escript.sh"]
   ["tests"            "gleam test"]
   ["playbook"         "bb scripts/run_playbook_tests.clj"]
   ["real-levels"      "bb scripts/verify_real_levels.clj"]
   ["artifact"         "bash scripts/test_artifact.sh"]
   ["release-contract" "bb scripts/test_release_contract.clj"]
   ["ci-contract"      "bb scripts/test_ci_contract.clj"]
   ["ship-io"          "bb scripts/test_ship_release_io.clj"]
   ["ship-load"        "bb scripts/test_ship_release_load.clj"]
   ["ship-changelog"   "bb scripts/test_ship_release_changelog.clj"]
   ["release-lock"     "bb scripts/test_release_lock.clj"]])

(defn run-gates!
  ;; Throws instead of exiting. System/exit does not unwind, so a `finally`
  ;; would never release the release lock and one red gate would block the next
  ;; two hourly ticks even after the fix landed.
  []
  (say "\n== gates ==")
  (loop [[[label cmd] & more] gates
         failures []]
    (if-not label
      (when (seq failures)
        (throw (ex-info (format "%d gate(s) failed: %s"
                                (count failures) (str/join ", " failures))
                        {:gate/failures failures})))
      (let [t0 (System/currentTimeMillis)
            res (sh cmd)
            ms (- (System/currentTimeMillis) t0)
            pass? (zero? (:exit res))]
        (say (format "  %-6s %-18s %5dms" (if pass? "ok" "FAIL") label ms))
        (when-not pass?
          (binding [*out* *err*]
            (println (str/join "\n"
                               (take-last 25 (str/split-lines
                                              (str (:out res) (:err res))))))))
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
   "chore" "### Housekeeping" "build" "### Build" "ci" "### CI"
   "style" "### Style" "revert" "### Reverted" "release" "### Release"
   "other" "### Other"})

(def known-order
  ["feat" "fix" "perf" "refactor" "docs" "test" "chore"
   "build" "ci" "style" "revert" "release" "other"])

(defn heading [t]
  (get section-titles t (str "### " (str/capitalize (str t)))))

(defn type-order
  "Known types in their authored order, then anything unrecognised
  alphabetically. Every type present is returned.

  This used to be a fixed vector walked with `(get by-type t)`, which silently
  dropped any commit whose type was not on the list — including every
  `release: vX` commit this script writes itself, and any `revert:`. A dropped
  revert reads as though the reverted change still shipped."
  [types]
  (concat (filter (set types) known-order)
          (sort (remove (set known-order) types))))

(defn changelog-section [version commits]
  (let [by-type (->> commits
                     (map (fn [line]
                            (let [[sha subject] (str/split line #"\t" 2)]
                              (assoc (classify subject) :sha sha))))
                     (group-by :type))
        order (type-order (keys by-type))
        today (str (java.time.LocalDate/now))
        body (for [t order
                   :let [items (get by-type t)]
                   :when (seq items)]
               (str (heading t) "\n\n"
                    (str/join "\n"
                              (for [{:keys [sha scope desc]} items]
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
;; The irreversible part. Each command is checked; a failure stops the run.

(defn push-and-tag! [version]
  (doseq [cmd [(str "git add gleam.toml CHANGELOG.md")
               (str "git commit -m 'release: v" version "'")
               (str "git tag -a v" version " -m 'v" version "'")
               "git push origin main"
               (str "git push origin v" version)]]
    (let [res (sh cmd)]
      (when-not (zero? (:exit res))
        (die! 1 "refusing to continue: `%s` failed\n%s%s" cmd (:out res) (:err res)))
      (say "  ok  " cmd))))

(defn create-release! [version section]
  (let [notes (str (fs/create-temp-file {:prefix "release-notes" :suffix ".md"}))
        _ (spit notes section)
        res (sh (format "gh release create v%s --title 'v%s' --notes-file %s"
                        version version notes))]
    (when-not (zero? (:exit res))
      (die! 1 "tag pushed but release creation failed\n%s%s" (:out res) (:err res)))
    (say "  ok  release published — publish.yml now builds and attaches the escript")
    (out (format "gh release view v%s --json url --jq .url" version))))

(defn guard-gh-ready!
  []
  ;; `gh` uses ambient auth. Without this guard an expired token surfaces at
  ;; the very last step — after the tag is pushed — leaving a tag with no
  ;; release and a half-shipped version number that cannot be unpublished.
  ;; Failing here costs nothing; failing there costs a version.
  (let [res (sh "gh auth status")]
    (when-not (zero? (:exit res))
      (die! 1 "refusing to ship: gh is not authenticated\n%s%s" (:out res) (:err res)))))

(defn guard-tag-unused! [tag]
  ;; A leftover tag from a previous run means this version number is spent.
  ;; Re-tagging would move a published tag; refusing is the only safe answer.
  (let [res (sh (format "git ls-remote --exit-code --tags origin refs/tags/v%s" tag))]
    (when (zero? (:exit res))
      (die! 1 "refusing to ship: tag v%s already exists on origin" tag))))

(defn publish-run
  ;; Ask gh for one line of plain text, not JSON. Parsing JSON with the EDN
  ;; reader throws on the first `:`, and a catch-all around it would turn "I
  ;; cannot read the answer" into "there is no answer" — the silent-lie shape
  ;; this whole script exists to avoid.
  [version]
  (let [res (sh (format (str "gh run list --workflow publish.yml --limit 20 "
                            "--json headBranch,status,conclusion,url "
                            "--jq '[.[] | select(.headBranch == \"v%s\")] | .[0] "
                            "| \"\\(.status) \\(.conclusion) \\(.url)\"'")
                       version))
        line (str/trim (:out res))]
    (when-not (or (zero? (:exit res)) (str/blank? line))
      {:unreadable (str (:out res) (:err res))})
    (when (and (zero? (:exit res)) (not (str/blank? line)) (not= line "null null null"))
      (let [[status conclusion url] (str/split line #" " 3)]
        {:status status :conclusion conclusion :url url}))))

(defn watch-publish! [version]
  ;; `gleam publish` happens in CI off the release event, so a Hex failure is
  ;; invisible to this script unless we go and look. Bounded and non-fatal: a
  ;; slow runner must not fail a release that already shipped, but silence
  ;; would let a broken Hex publish sit unnoticed until someone tried to
  ;; depend on the version.
  (say "\n== publish.yml ==")
  (loop [n 0]
    (let [run (publish-run version)]
      (cond
        (:unreadable run)
        (do (say (format "  ?    could not read publish status — check: gh run list --workflow publish.yml\n%s"
                         (:unreadable run)))
            :unknown)

        (nil? run)
        (do (say "  ?    no publish run for this tag yet — check: gh run list --workflow publish.yml")
            :unknown)

        (= "completed" (:status run))
        (do (if (= "success" (:conclusion run))
              (say "  ok   publish succeeded — Hex package + release assets")
              (say (format "  FAIL publish concluded %s — %s" (:conclusion run) (:url run))))
            (:conclusion run))

        (>= n 8)
        (do (say (format "  ..   publish still %s — %s" (:status run) (:url run)))
            :pending)

        :else
        (do (Thread/sleep 15000) (recur (inc n)))))))

;; ---------------------------------------------------------------------------

(defn -main []
  (when-not (fs/exists? (str repo "/gleam.toml"))
    (die! 2 "not a gleamunison checkout: %s" repo))

  (say "ship_release: " repo (if dry-run? "  [dry run]" ""))

  (guard-tree-clean!)
  (guard-on-main!)
  (guard-not-behind!)
  (guard-gh-ready!)

  (let [tag (last-tag)
        from (current-version)
        to (next-minor from)
        commits (commits-since tag)]
    (guard-something-to-ship! tag)
    (guard-tag-unused! to)
    (say (format "  %d commit(s) since %s; %s -> %s" (count commits) tag from to))

    (if dry-run?
      (do (say "\n== would run ==")
          (doseq [[label cmd] gates] (say (format "  %-18s %s" label cmd)))
          (say (format "\n== would ship ==\nv%s, %d changelog entries, tag, push, release"
                       to (count commits)))
          (say "\ndry run: nothing changed"))
      (do
        (acquire-lock!)
        (try
          (run-gates!)
          (say "\n== release ==")
          (bump-version! from to)
          (let [section (changelog-section to commits)]
            (prepend-changelog! section)
            (push-and-tag! to)
            (let [url (create-release! to section)]
              (say (format "\nshipped v%s — %s" to url))
              (watch-publish! to)))
          (catch clojure.lang.ExceptionInfo e
            ;; Release first, then exit: System/exit does not unwind, so the
            ;; finally below would never run and one red gate would hold the
            ;; lock for two hours of hourly ticks.
            (release-lock!)
            (die! 1 "\nrefusing to ship: %s" (ex-message e)))
          (finally (release-lock!)))))))

;; Run only when executed as a script, never when loaded by a test.
;;
;; Babashka sets *file* to the file being loaded and the `babashka.file`
;; system property to the script being run; those differ exactly when this
;; file is load-file'd from somewhere else. That is the seam a test needs.
;; Verified in bb: direct run -> equal, load-file'd -> not equal.
;;
;; An env-var opt-out was rejected on purpose. A leaked variable would turn
;; the hourly cron into a green no-op — the one failure worse than a red one,
;; because nothing is reported and nothing ships. This gate has no such
;; setting: running the file as a script always runs the release.
(when (= (str *file*) (System/getProperty "babashka.file"))
  (-main))
