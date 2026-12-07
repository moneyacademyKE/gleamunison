(ns release-lock
  "Who holds the release lock, and is that holder still alive?

   The lock is a file in `.git/` holding `<pid> <iso-instant>`. Deciding whether
   it is still held is a pure function over the holder text, a clock, and a
   liveness oracle; the IO is three one-line wrappers around it.

   That split exists because the interesting failure is a *stale* lock. A run
   killed mid-gate leaves the file behind, and a reader that cannot tell 'dead
   process' from 'live process' refuses every later tick forever. That is not
   hypothetical: the first version of this lock asked `/proc`, which does not
   exist on macOS, and computed the holder's age with a bare
   `java.time.Instant/now` that throws in Babashka — so the age fell back to
   0.0, `(< 0.0 2.0)` was true, and a single killed run wedged the hourly cron
   permanently. The pure function makes every one of those branches testable.

   Statuses, and the reason each one exists:

     :free    no lock file
     :stale   takeable — the writer is gone, or cannot be identified
     :held    someone is really running a release

   Rules, in order:
     1. no file                       -> :free
     2. unparseable                   -> :stale (a truncated write is a dead
                                         writer: the format is `pid instant`
                                         and it is written in one spit)
     3. pid alive, age <= threshold   -> :held
     4. pid alive, age >  threshold   -> :stale (pid reuse: a release takes
                                         minutes, so a two-hour-old holder pid
                                         that now answers is somebody else)
     5. pid dead                      -> :stale (a provably dead pid holds
                                         nothing, whatever its age)

   Rule 5 deliberately ignores age. An earlier version required the lock to be
   old *and* the pid dead, which meant a crash during a slow gate blocked the
   next tick even though the process was demonstrably gone. If we can prove the
   holder is dead, the age is not evidence of anything."
  (:require [babashka.fs :as fs]
            [clojure.string :as str]))

(def default-stale-hours
  "A real release run takes about two minutes. Two hours is generous enough to
   survive a slow CI-shaped gate run and short enough that pid reuse cannot
   wedge the schedule."
  2)

(defn parse-holder
  "Holder text -> {:pid n :started instant}, or nil when it cannot be read.

   Nil is a first-class answer: an unparseable lock names no holder."
  [text]
  (let [[pid-str ts-str] (str/split (str/trim (str text)) #"\s+" 2)]
    (when (and pid-str ts-str)
      (when-let [pid (parse-long pid-str)]
        (try
          {:pid pid :started (java.time.Instant/parse ts-str)}
          (catch Exception _ nil))))))

(defn pid-alive?
  "Is this pid a live process? Cross-platform, unlike /proc.

   Returns false for a pid nobody owns. An exception here is 'cannot tell', and
   'cannot tell' must not mean 'held forever' — so it reads as not alive and the
   age rule in `status` takes over."
  [pid]
  (try
    (-> (java.lang.ProcessHandle/of (long pid))
        (.orElse nil)
        (.isAlive))
    (catch Exception _ false)))

(defn status
  "Decide whether the lock is free, stale, or genuinely held.

   `opts` injects the two things a test needs to be deterministic:
     :now             instant to measure age against
     :alive?          predicate replacing the real liveness probe
     :stale-hours     age past which a live pid is presumed recycled"
  ([holder-text] (status holder-text {}))
  ([holder-text {:keys [now alive? stale-hours]
                 :or {now (java.time.Instant/now)
                      alive? pid-alive?
                      stale-hours default-stale-hours}}]
   (let [parsed (parse-holder holder-text)]
     (cond
       (str/blank? (str/trim (str holder-text)))
       {:status :free :reason "no lock file"}

       (nil? parsed)
       {:status :stale
        :reason "lock is unreadable — a truncated write means a dead writer"}

       (not (alive? (:pid parsed)))
       {:status :stale
        :reason (format "pid %d is not running" (:pid parsed))}

       :else
       (let [age-hours (/ (.until (:started parsed) now
                                  java.time.temporal.ChronoUnit/MINUTES)
                          60.0)]
         (if (> age-hours stale-hours)
           {:status :stale
            :reason (format "pid %d answers but the lock is %.1fh old (pid reuse)"
                            (:pid parsed) age-hours)}
           {:status :held
            :reason (format "pid %d is alive (%.1fh into its run)"
                            (:pid parsed) age-hours)}))))))

(defn read-holder
  "Current lock file contents, or \"\" when there is no lock."
  [lock-file]
  (if (fs/exists? lock-file)
    (try (slurp lock-file) (catch Exception _ ""))
    ""))

(defn inspect
  "Status of the lock at `path`, reading it from disk. IO is only here."
  ([path] (inspect path {}))
  ([path opts] (status (read-holder path) opts)))

(defn take!
  "Write our pid and start instant into the lock file."
  [lock-file]
  (spit lock-file (format "%d %s"
                          (.pid (java.lang.ProcessHandle/current))
                          (java.time.Instant/now))))

(defn release! [lock-file]
  (fs/delete-if-exists lock-file))
