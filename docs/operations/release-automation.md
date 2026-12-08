# Ship it on a schedule: the release seam closed, and the cron that runs it

**Date:** 2026-12-07 (EAT)
**Repo:** `~/gleamunison` @ `964b4a0`, `origin/main` level with local, CI green
**Scope:** fix the release-asset provenance seam from v3.29.0, then make the
release playbook an executable that runs hourly.

---

## 1. The seam, closed

`publish.yml` published the Hex package and never touched the release assets.
So the escript on the v3.29.0 release page was built on a laptop and uploaded by
hand — the one file on the release that no gate had ever seen. Same for v3.28.0.
Not new breakage; an unwired joint.

The workflow now builds the escript in CI and attaches it, in this order:

1. `gleam run -m gleam_hexpm_publish`-style build steps already present
2. **build assets** — `./gleamunison_escript version` must equal the tag, or the
   job stops before anything is public
3. `sha256sum` → `gleamunison_escript.sha256`
4. `gh release upload <tag> gleamunison_escript gleamunison_escript.sha256 --clobber`
5. `gleam publish --yes` — last, because assets can be re-uploaded and a Hex
   version cannot be un-published

Three details that matter:

- **`permissions: contents: write`.** `gh release upload` writes to the release.
  Without an explicit grant the token is read-only on hardened repos and the step
  fails *after* the Hex package is already public — the worst ordering.
- **The tag comes from `github.event.release.tag_name`, not `git describe`.**
  `checkout` fetches one ref by default, so `describe` can come back empty on a
  release event and the asset step dies for a reason unrelated to the binary.
- **A six-check contract.** `scripts/test_ci_contract.clj` now pins all of the
  above, including a control assertion that the asset detector still detects.
  Proved red against the pre-fix workflow (`e267a18`): `FAIL
  publish-attaches-escript…`. Green against the fix.

## 2. The playbook, as a program

`scripts/ship_release.clj` is the v3.29.0 release procedure written down as
code: the same gates, in the same order, with the same refusals.

```
bb scripts/ship_release.clj              # ship (or idle, if nothing to ship)
bb scripts/ship_release.clj --dry-run    # rehearse: guards + gate plan, no writes
bb scripts/ship_release.clj --verbose    # say "idle tick" instead of silence
bb scripts/ship_release.clj --force      # release even with no src/test change
```

**Guards, cheapest first.** Dirty tree → refuse. Not on `main` → refuse. Behind
`origin/main` → refuse. Nothing in `src/`, `test/` or `gleam.toml` since the last
tag → **exit 0, silently**. That last one is the design decision worth naming: a
cron that announces "nothing happened" every hour trains you to ignore it, so an
idle tick is silence, not a status message. `--verbose` is for a human asking.

**The gate table**, in CI order:

| gate | command |
|---|---|
| format | `gleam format --check src test` |
| build | `gleam build` |
| escript | `bash ./build_escript.sh` |
| tests | `gleam test` |
| playbook | `bb scripts/run_playbook_tests.clj` |
| real-levels | `bb scripts/verify_real_levels.clj` |
| artifact | `bash scripts/test_artifact.sh` |
| release-contract | `bb scripts/test_release_contract.clj` |
| ci-contract | `bb scripts/test_ci_contract.clj` |

**Then:** bump `gleam.toml` minor, generate the changelog section *from the
commits in this release* (so it cannot claim work that isn't in the tree), commit,
tag, push, `gh release create`.

**What it refuses to do.** No patch or major bumps (minor only, on purpose). No
hand-edited changelogs. No skipping a red gate. No release when the change is
docs or chore only — a minor bump spends a version number, and Hex versions
cannot be taken back.

## 3. The cron

Registered in Theseus `state/schedules.edn` as a **command-lane** schedule, so it
never touches an LLM and never burns a token:

```clojure
{:schedule/id "gleamunison-release"
 :schedule/command "/Users/moe/.local/bin/bb /Users/moe/gleamunison/scripts/ship_release.clj"
 :cwd "/Users/moe/gleamunison"
 :schedule/cron "0 * * * *"
 :schedule/deliver-to {:chat-id -1004253270604 :thread-id 161}}
```

Verified live, not assumed:

- `due-schedules` fires it at `14:00` and not at `14:37` — the cron expression
  parses and matches as intended.
- The pre-existing five schedules are byte-identical in the rewritten file.
- `run-schedule!` was fired through the real command lane and returned `:ok`.
- Delivery is silent on an idle tick because the script prints nothing, and the
  lane only posts non-blank output. A real ship posts the gate table and the
  release URL.

## 4. Bugs that running found, and reading would not

The script was rehearsed against a throwaway clone plus a throwaway bare remote
plus a stub `gh` that records its arguments — never the real repo, never the real
GitHub. Eight real defects fell out, each of which would have killed the first
scheduled release. The last one was found by the cron itself, in production,
after it went live — the only kind of evidence a rehearsal cannot produce:

1. **`%h\t%s` lost its tab to the shell.** Tokenized as `%ht%s`, the backslash
   never reached git, so the log came back empty and the script announced
   *"0 commit(s) since v3.29.0"* with six commits in range — an empty changelog
   on a shipped release. Fixed with git's own `%x09`.
2. **`scripts/test_artifact.sh` is committed mode 644.** A bare invocation is
   *Permission denied* on any fresh clone. CI passes because CI calls `bash`.
   All shell gates now go through `bash`; a gate should not depend on mode bits.
3. **Gate order was written for this laptop.** `real-levels` probes
   `./gleamunison_escript`, which is gitignored — it exists here and not in a
   clone. Ordered for the clone now: `escript` builds before anything probes it.
4. **A red gate held the release lock.** `System/exit` does not unwind, so the
   `finally` never released it and one red gate would have blocked the next two
   hourly ticks *after* the fix landed, because staleness is two hours.
   `run-gates!` throws now; `-main` converts the exception to an exit code after
   releasing. Proved by rehearse-red: `exit=1`, lock left behind: **no**, tags
   created: **0**, and the refusal named all eight gates.

5. **The lock's liveness probe read `/proc`.** `acquire-lock!` asked whether the
   holder pid was alive by checking `/proc/<pid>` — a Linux filesystem that does
   not exist on macOS, where the cron actually runs. The probe therefore
   answered "not alive" for *every* pid, including a live one, and the only
   thing preventing a trampled run was the two-hour age window. A crash during
   a slow gate blocked the next two hourly ticks even though the process was
   provably gone; a genuinely concurrent run was caught by elapsed time rather
   than by liveness. The probe is now `ProcessHandle/of(pid).isAlive`, and the
   decision moved into `scripts/release_lock.clj` as a pure function with an
   injectable oracle. `scripts/test_release_lock.clj` is 18 checks, and it was
   proved red on the old probe before being trusted: swapping `ProcessHandle`
   back to the `/proc` check turns "dead pid, fresh lock" green when it must be
   red.

6. **A refusal that nobody could read.** `die!` wrote its reason to `*err*`
   only. The unattended scheduler that fires the hourly cron keeps **stdout**
   only, so the recorded tick was `exit 1` with an empty output field — four
   times in a row, while the reason sat in a stream that was thrown away. A red
   tick with no reason is worse than a red tick with a wrong reason: the first
   teaches you to ignore red. `die!` now says its reason on stdout *and* keeps
   the stderr copy a terminal user expects. `scripts/test_ship_release_io.clj`
   is 6 checks and is proved red against the old script
   (`SHIP_RELEASE_SCRIPT=build/ship_old.clj`), where checks 2 and 3 fail exactly
   as production did. It refuses to assert *which* guard fires — that order is
   policy, and a test that pins it goes red when you edit an unrelated file.

Plus one legibility fix: a checkout with no upstream reported an empty
behind-count and refused to ship with a blank number in the sentence.

7. **A script nothing could test.** `ship_release.clj` ended in a bare
   `(-main)`, so loading it shipped a release. Every check therefore had to
   spawn the whole program against a planted lock and hope the *first* guard was
   the one under test — which is why the `die!` gate above has to refuse to
   assert which guard fires. The last line is now guarded on
   `(= (str *file*) (System/getProperty "babashka.file"))`: true when the file
   is the script being run, false when a test `load-file`s it. Verified in bb
   both ways before being relied on. `scripts/test_ship_release_load.clj` is 7
   checks and carries a **control**: it strips the guard, confirms `-main` *does*
   then run, and fails if the stripping stops mattering — so the test cannot
   pass by measuring nothing. An env-var opt-out was rejected deliberately: a
   leaked variable would turn the hourly cron into a green no-op, the one
   failure worse than a red one.

8. **The changelog dropped commits.** `changelog-section` walked a fixed
   list of eight commit types and rendered only those, so any type not on it
   was silently absent from the release notes. The list omitted `release` —
   the type this script's own commits use — and `revert`, which is the
   dangerous one: a dropped revert reads as though the reverted change still
   shipped. `type-order` now returns every type present, known ones in their
   authored order and the rest alphabetically. `scripts/test_ship_release_changelog.clj`
   is 10 checks and carries a **control**: it recreates the old renderer and
   asserts it drops a commit from the fixture, so the gate fails if the bug it
   guards against stops being reachable.

Plus two guards that close the irreversible-window risks named below:
`guard-gh-ready!` runs `gh auth status` *before* the version bump, so an expired
token costs nothing instead of leaving a pushed tag with no release; and
`guard-tag-unused!` asks origin whether `v<next>` already exists and refuses
rather than re-tagging a spent version number.

## 5. Rehearsal receipts

**Green path** — clone + bare remote + stub `gh`, one real `src/` commit:

- `6 commit(s) since v3.29.0; 3.29.0 -> 3.30.0`
- all nine gates `ok`
- remote bare repo now holds `refs/tags/v3.30.0`
- `CHANGELOG.md` opens with `## What's New in v3.30.0`, generated from commits
- `gh` recorded: `release create v3.30.0 --title v3.30.0 --notes-file …`

**Red path** — same harness, deliberately unformatted source:

- `refusing to ship: 8 gate(s) failed: format, build, escript, tests, playbook,
  real-levels, artifact, release-contract`
- `exit=1`, lock released, zero tags created

**Real repo** — `964b4a0`, tree clean, `origin/main` level with local, CI `test`
green on `964b4a0` and on the commit before it. The script itself reports
*"nothing to ship"* here, correctly: the last four commits touch `scripts/` and
`docs/`, not `src/`, `test/` or `gleam.toml`.

**Real cron tick, shipped.** Two ticks then did the whole job unattended:
`v3.30.0` (tag on `9fb6b16`) and `v3.31.0` (tag on `0664cc1`), both cut by
`scripts/ship_release.clj` rather than by hand, both with a GitHub release and
a Hex package (`3.31.0` is the current stable). The rehearsal argument is
settled — the schedule ships.

**Real cron tick, refused.** Ticks either side of those two exited 1 with an
**empty** output field. That was the fourth defect below: `die!` spoke only to
stderr and the scheduler keeps stdout, so the cron went red four times with no
reason attached.

## 6. Residual risk, stated plainly

- **The cron is proven for the happy path, not for the recovery path.** Two
  unattended ships landed end to end. A tick that dies *between* `git push
  origin v<x>` and `gh release create` has still never been rehearsed, and
  cannot be automated away — the tag is public by then.
- **`gh` auth is now checked up front, but the token can still expire between
  the check and the release call.** `guard-gh-ready!` narrows the window from
  "minutes and a pushed tag" to "seconds", it does not close it. `--dry-run`
  does not exercise the real call at all.
- **Tag pushed before release created.** The window is real but now guarded on
  both sides: the tag is refused if origin already has it, and `gh` is
  confirmed authenticated before anything irreversible happens. A failure
  between `git push origin v<x>` and `gh release create` still leaves a tag
  without a release — recoverable by hand, and it must be recovered by hand
  because the tag is already public.
- **`--force` can spend a version number on nothing.** It exists for the case
  where you want a release for a docs-only change; it is not wired into the cron.
- **Local agent state is not a dirty tree.** `.beads/` is gitignored because a
  claim writes a lease timestamp, which would otherwise keep `git status
  --porcelain` non-empty and the hourly tick refusing to ship. The refusal is
  correct — a real uncommitted edit must still stop a release — it was just
  tripping on tooling state instead of source. `.bankai/` was already ignored
  for the same reason.
- **Hex publish failures are invisible to the script.** `gleam publish` happens
  in `publish.yml`, triggered by the release event. A Hex failure surfaces as a
  red CI run, not as a failed cron — and the tag would already be out.

## 7. Files

| file | change |
|---|---|
| `.github/workflows/publish.yml` | builds + attaches escript and checksum, `contents: write`, tag from event |
| `scripts/test_ci_contract.clj` | six new checks incl. a control assertion |
| `scripts/ship_release.clj` | new — the release playbook as an executable |
| `scripts/release_lock.clj` | new — pure lock decision, portable liveness probe |
| `scripts/test_release_lock.clj` | new — 18 checks, red on the `/proc` probe |
| `scripts/test_ship_release_io.clj` | new — 6 checks, refusal must reach stdout |
| `scripts/test_ship_release_load.clj` | new — 7 checks incl. a control on the load gate |
| `scripts/test_ship_release_changelog.clj` | new — 10 checks; control recreates the old renderer |
| `.github/workflows/test.yml` | runs the lock test in `release-gates` |
| `docs/operations/releasing.md` | new — guards, gate order, lock semantics, refusals |
| `~/theseus/state/schedules.edn` | `gleamunison-release`, hourly, command lane |
