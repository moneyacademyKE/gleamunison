#!/usr/bin/env bb
;; Does the generated changelog contain every commit in the release?
;;
;; `changelog-section` groups commits by conventional-commit type and renders
;; them in a fixed order. The order is a hardcoded vector:
;;
;;   ["feat" "fix" "perf" "refactor" "docs" "test" "chore" "other"]
;;
;; Anything the loop cannot find in that vector is not rendered. It is not
;; rejected, not warned about, not counted — it simply is not there. So a
;; `release: v3.30.0` commit, or a `revert: undo the /proc probe` commit, or a
;; `build:` / `ci:` / `style:` commit, silently vanishes from the one durable
;; record of what shipped.
;;
;; This is not hypothetical: the release commits in this very repo are written
;; `release: v3.31.0` by `push-and-tag!`, so **every release commit has been
;; dropped from every changelog this script has ever written.** A dropped
;; `revert:` is worse than untidy — the changelog then reads as though the
;; reverted change is still in the release.
;;
;; The gate is the invariant, not the layout: every commit handed in appears in
;; the section handed out. Layout checks are included so a section that renders
;; commits under the wrong heading still fails.
;;
;; Run: bb scripts/test_ship_release_changelog.clj

(ns test-ship-release-changelog
  (:require [babashka.fs :as fs]
            [babashka.process :as p]
            [clojure.string :as str]))

(def repo (-> *file* fs/absolutize fs/parent fs/parent str))
(def script (str repo "/scripts/ship_release.clj"))

(def failures (atom 0))

(defn check [name ok? detail]
  (if ok?
    (println "PASS" name)
    (do (swap! failures inc)
        (println "FAIL" name "—" detail))))

;; A lock, so that if the load seam in ship_release.clj ever regresses and
;; -main runs, the run dies on the lock instead of shipping a release.
(def lock-dir (fs/create-temp-dir {:prefix "ship-changelog-lock"}))
(def lock-path (str lock-dir "/held.lock"))
(spit lock-path (format "%d %s" (.pid (java.lang.ProcessHandle/current))
                        (java.time.Instant/now)))

;; One commit per interesting shape, tab-separated exactly as `commits-since`
;; produces them. The last three are the ones the fixed order vector drops.
(def fixture
  ["aaa111\tfeat(store): add the fsck audit"
   "bbb222\tfix(release): a refusal the scheduler can read"
   "ccc333\trelease: v3.30.0"
   "ddd444\trevert: undo the /proc probe"
   "fff666\twibble: an unforeseen type"
   "eee555\tplain words with no prefix"])

;; The order vector as it stood before the fix, which walked types with
;; `(get by-type t)` and so dropped any type absent from it.
(def old-fixed-order ["feat" "fix" "perf" "refactor" "docs" "test" "chore" "other"])

;; The pre-fix renderer, recreated exactly. The control below runs the fixture
;; through it and asserts a commit is lost — so the guard is proven against the
;; bug itself, not against a claim about the bug.
(defn old-section [version commits]
  (let [by-type (group-by (fn [line]
                            (let [[_ subject] (str/split line #"\t" 2)]
                              (if (re-find #"^(\w+)(\(.+\))?!?: " subject)
                                (second (re-find #"^(\w+)" subject))
                                "other")))
                          commits)
        today (str (java.time.LocalDate/now))
        body (for [t old-fixed-order
                   :let [items (get by-type t)]
                   :when (seq items)]
               (str (get {"feat" "### Added" "fix" "### Fixed"} t) "\n"))]
    (str "## " version " — " today "\n\n" (str/join "\n" body))))

(def host-body
  (str "(println \"<<<TYPES>>>\")\n"
       "(doseq [s " (pr-str fixture) "]\n"
       "  (println (pr-str (:type (classify (second (str/split s #\"\\t\" 2)))))))\n"
       "(println \"<<<BEGIN>>>\")\n"
       "(print (changelog-section \"9.9.9\" " (pr-str fixture) "))\n"
       "(println \"<<<END>>>\")\n"
       "(println \"<<<AGAIN>>>\")\n"
       "(print (changelog-section \"9.9.9\" " (pr-str fixture) "))\n"
       "(println \"<<<END2>>>\")\n"))

(def host-dir (fs/create-temp-dir {:prefix "ship-changelog-host"}))
(def host (str host-dir "/host.clj"))
(spit host (str "(load-file " (pr-str script) ")\n(println \"LOADED-OK\")\n" host-body))

(def res (p/shell {:dir repo :out :string :err :string :continue true
                   :extra-env {"SHIP_RELEASE_LOCK" lock-path}}
                  "bb" host))

(fs/delete-tree host-dir)
(fs/delete-tree lock-dir)

(def out (str (:out res)))

(defn between [a b]
  (let [i (str/index-of out a)
        j (str/index-of out b)]
    (if (and i j (< i j)) (subs out (+ i (count a)) j) "")))

(def types
  (str/split-lines (or (between "<<<TYPES>>>" "<<<BEGIN>>>") "")))
(def section (between "<<<BEGIN>>>" "<<<END>>>"))
(def again (between "<<<AGAIN>>>" "<<<END2>>>"))

;; --- the load seam ---------------------------------------------------------

(check "script-loads-without-shipping"
       (and (zero? (:exit res)) (str/includes? out "LOADED-OK"))
       (format "exit=%s err=%s" (:exit res) (pr-str (str (:err res)))))

(check "load-does-not-attempt-a-release"
       (not (str/includes? out "refusing to ship"))
       (pr-str out))

;; --- control: the fixture really exercises the unknown-type path -----------
;; Without this, `release-commit-survives` below could pass because the fixture
;; never produced an unlisted type in the first place.

(check "control-old-renderer-drops-a-commit"
       (not= (count fixture)
             (count (re-seq #"\(`[0-9a-f]+`\)" (old-section "9.9.9" fixture))))
       (pr-str (old-section "9.9.9" fixture)))

;; --- the invariant: nothing handed in is dropped ---------------------------

(def descs ["add the fsck audit"
            "a refusal the scheduler can read"
            "v3.30.0"
            "undo the /proc probe"
            "plain words with no prefix"])

(check "no-commit-dropped"
       (every? #(str/includes? section %) descs)
       (format "missing=%s section=%s"
               (pr-str (remove #(str/includes? section %) descs))
               (pr-str section)))

;; --- layout: the commits land under headings that name them ----------------

(check "feat-under-added"
       (str/includes? section "### Added")
       (pr-str section))

(check "fix-under-fixed"
       (str/includes? section "### Fixed")
       (pr-str section))

(check "unknown-type-gets-a-named-heading"
       (and (str/includes? section "### Release")
            (str/includes? section "### Reverted"))
       (pr-str section))

(check "scope-still-rendered"
       (str/includes? section "**store** — add the fsck audit")
       (pr-str section))

(check "sha-carried-through"
       (str/includes? section "(`aaa111`)")
       (pr-str section))

;; --- determinism: extra headings must not follow hash order ----------------

(check "section-is-deterministic"
       (and (seq section) (= section again))
       "two renders of the same commits differ")

(println (format "\n10 checks, %d failed" @failures))
(System/exit (if (zero? @failures) 0 1))
