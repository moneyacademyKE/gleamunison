# What changed in gleamunison — v3.28.0 → HEAD

**Range:** `v3.28.0` (`ca524b0`, 2026-11-12 21:23 EAT) → `0412b24` (2026-12-08 17:17 EAT)
**Commits:** 145 · **Files:** 204 · **Diff:** +5,905 / −2,931
**Releases shipped:** 7 minors — v3.29.0, v3.30.0, v3.31.0, v3.32.0, v3.33.0, v3.34.0, v3.35.0

All figures below are read from git and the local test run, not from memory.

---

## The one-line version

The source shrank by 651 lines net while gaining a new command and 19 more
tests. 78 of the 145 commits are `refactor`. This was a subtraction campaign
with a feature bolted to the front of it.

| Area | Files | Insertions | Deletions | Net |
|---|---|---|---|---|
| `src/` | 110 | 1,859 | 2,510 | **−651** |
| `test/` | 51 | 1,506 | 309 | +1,197 |
| `scripts/` | 16 | 1,466 | 20 | +1,446 |
| `docs/` | 18 | 765 | 76 | +689 |
| `.github/` | 2 | 101 | 7 | +94 |

Tests: **876 → 895 passing, no failures.** Longest module still well under the
443-line ceiling; no new file was added to `src/` except the fsck pair.

---

## 1. The new capability: the store audits itself

**`gleamunison fsck`** (v3.29.0) — `src/gleamunison/store_report.gleam` +
`src/gleamunison/cli_fsck.gleam`, tested by `test/store_report_test.gleam`.

Every blob is re-verified against its own address. Definitions are decoded,
the dependency graph is walked from each branch's bindings, and definitions
that are intact but unreachable get named. Exits 1 on damage.

`store_report` is deliberately pure — blobs, absent refs, per-branch bindings,
and the pointer set go in; findings come out. That is what made the audit
testable without IO, and it is why the whole thing fits in two modules.

fsck is read-only by construction, and a test asserts the store file is
byte-identical after a run.

---

## 2. The subtraction campaign

The 78 refactor commits follow one rule: **one owner per decision.** Each one
found a number, a string, or a branch that existed in two places and made one
of them the source.

- `definition_codec` owns the GUDEF envelope marker (v3.30.0)
- one owner for the CLI's unexpected-argument refusal (v3.30.0)
- one owner for the HTTP request deadline (v3.33.0)
- refusal sentences built from the const that owns the number (v3.33.0)
- one const owns the signature arity ceiling (v3.34.0)
- the attempts refusal built from `max_attempts` (v3.34.0)

And a parallel theme: **delete the Result that cannot fail.**

- `unload_binary` returns `Nil`, not a `Result` nobody can unwrap into an error (v3.32.0)
- the always-empty CLI override tier is gone entirely (v3.32.0)
- a telemetry failure is a value, never a raise (v3.31.0)
- LLM budget refusals are returned as values instead of raised (v3.31.0)

That last pair matters more than it reads: a `raise` inside a handler turns a
recoverable condition into a crashed continuation. Values compose; throws
abort.

---

## 3. The release automation (new, and it earned its keep)

Before this session there was no cron, no lock, no ship script. There is now:

- `scripts/ship_release.clj` — the whole playbook: gates, version bump,
  changelog from commits, tag, push, GitHub release, Hex publish, artifacts.
- `scripts/release_lock.clj` + `test_release_lock.clj` — 18 checks
- `scripts/test_ship_release_io.clj` (6), `test_ship_release_load.clj` (7),
  `test_ship_release_changelog.clj` (10)
- `docs/operations/release-automation.md`, `docs/operations/releasing.md`

**Five real defects were found in it, four of which would have killed the
first scheduled run:**

1. The liveness probe read `/proc/<pid>` — a Linux path. The cron runs on
   macOS, so a live lock looked dead and two releases could race. Fixed in
   `cd2e443` with `ProcessHandle`.
2. `die!` wrote refusals to stderr; the scheduler keeps stdout only. Four
   hourly ticks were recorded as `exit 1` with an empty output field — red and
   mute. Fixed in `1f650dd`.
3. The script ended in a bare `(-main)`, so *loading* it fired a release. No
   test could touch it without shipping. Now gated on being the script being
   run — verified both ways in Babashka. An env-var opt-out was rejected: a
   leaked variable turns the hourly cron into a green no-op.
4. The changelog walked a fixed list of commit types and dropped the rest —
   including `release` (the type its own commits use) and `revert` (the
   dangerous one, since a dropped revert reads as though the change still
   shipped). Fixed in `299f74d`.
5. The release page had no CI provenance. `publish.yml` now builds the
   escript, checks it reports the tag's version, writes the checksum, and
   attaches both *before* `gleam publish`, because assets can be replaced
   after publication but a package version cannot.

---

## 4. CI and gates

- `gate-batteries` job added, plus `scripts/test_verification_contract.clj`
  enforcing battery-list parity between CI and the owner gate list. A battery
  missing from CI is a battery nobody runs on a pull request.
- The macOS runner stopped being fanned across every OTP version — it was the
  scarce resource and it was cancelling.
- Eleven pinned port literals replaced with ephemeral binding (`5390c34`,
  then the gate scripts in `0412b24`).
- `diff-check` and the LOC ceiling are now enforced contracts, not advice.

---

## 5. Housekeeping that mattered

- The tracked `gleamunison_escript` binary was **deleted and gitignored**. It
  was frozen at v3.11.0 from an August commit — seventeen versions stale,
  predating the `version` command entirely — so a fresh clone ran an ancient
  binary and `scripts/test_artifact.sh` failed against it before any build.
  `./build_escript.sh` reproduces it byte-identically (same sha256 twice).
- Six stale linked worktrees, ten local branches, 13 scratch logs, and an
  unreferenced empty directory removed. The checkout is now one branch, one
  worktree, zero stashes, zero untracked files.

---

## 6. Honest caveats

- **CI on HEAD is not yet green.** Run `48085997110` (`0412b24`) shows
  `release-gates` success and `test (ubuntu-latest)` success, but
  `test (macos-latest)` was **cancelled** — runner queue timeout, not a test
  failure — which marks the whole run `failure`. The failed job has been
  rerun and was queued at the time of writing. The prior commit `9c364eb` is
  green.
- **Local green is not proof.** That lesson was learned the hard way this
  session: two failures were invisible locally and only CI caught them.
- **`gleam test` was run, not the full playbook.** The 895-test result is the
  Gleam suite. The 930-check playbook and the gate batteries were green at
  the last full run (`299f74d`) but were not re-run against `0412b24` alone.
- **No performance claims.** Nothing here was benchmarked. The line-count
  reduction is measured; any speed or memory improvement is unmeasured and
  therefore unclaimed.
