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

## 4. Bugs the rehearsal found that reading would not

The script was rehearsed against a throwaway clone plus a throwaway bare remote
plus a stub `gh` that records its arguments — never the real repo, never the real
GitHub. Four real defects fell out, each of which would have killed the first
scheduled release:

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

Plus one legibility fix: a checkout with no upstream reported an empty
behind-count and refused to ship with a blank number in the sentence.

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

## 6. Residual risk, stated plainly

- **The first real scheduled ship is still unproven.** Every path has been
  rehearsed against a clone, but no cron tick has yet produced a genuine
  `v3.30.0` on GitHub and Hex. The first hour with a `src/` change is the real
  test.
- **`gh` in the cron uses ambient auth.** The script shells out to `gh release
  create` and relies on the local `gh` token. If that token expires, the script
  fails at the last step — *after* the tag is pushed. The tag would then exist
  without a release, which is recoverable by hand but ugly. A pre-flight
  `gh auth status` check is the obvious next hardening.
- **Tag pushed before release created.** Same window, same shape. `--dry-run`
  does not exercise it.
- **`--force` can spend a version number on nothing.** It exists for the case
  where you want a release for a docs-only change; it is not wired into the cron.
- **Hex publish failures are invisible to the script.** `gleam publish` happens
  in `publish.yml`, triggered by the release event. A Hex failure surfaces as a
  red CI run, not as a failed cron — and the tag would already be out.

## 7. Files

| file | change |
|---|---|
| `.github/workflows/publish.yml` | builds + attaches escript and checksum, `contents: write`, tag from event |
| `scripts/test_ci_contract.clj` | six new checks incl. a control assertion |
| `scripts/ship_release.clj` | new — the release playbook as an executable |
| `docs/operations/releasing.md` | new — guards, gate order, lock semantics, refusals |
| `~/theseus/state/schedules.edn` | `gleamunison-release`, hourly, command lane |
