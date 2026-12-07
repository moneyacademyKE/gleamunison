# Releasing

Two ways to ship: a human at a keyboard, or the hourly cron. Both run the same
script, so there is one release procedure, not two that drift.

```
bb scripts/ship_release.clj            # ship now, if there is something to ship
bb scripts/ship_release.clj --dry-run  # say what would happen; change nothing
bb scripts/ship_release.clj --force    # ship even with no src/test changes
bb scripts/ship_release.clj --verbose  # speak on idle ticks (default: silent)
```

## What it does

1. **Guards**, cheapest first. Dirty tree → refuse. Not on `main` → refuse.
   `origin/main` ahead of local → refuse. No commits since the last tag that
   touch `src/`, `test/`, or `gleam.toml` → exit 0, silently. Docs and chore
   commits alone never justify a minor version.
2. **Gates**, in the order CI runs them, stopping at the first failure:
   `format`, `build`, `escript`, `tests`, `playbook`, `real-levels`, `artifact`,
   `release-contract`, `ci-contract`.
3. **Version** bumped in `gleam.toml` by one minor.
4. **Changelog** generated from the commits in the release — grouped by
   conventional-commit type, each line carrying its short hash. It cannot claim
   work that is not in the tree, because it is built from the tree.
5. **Commit, tag, push**, then a GitHub release whose notes are that changelog.

`publish.yml` fires on `release: published`, runs the gates again on the tagged
tree, builds the escript, uploads it plus its `.sha256` to the release, and
publishes to Hex last. The binary on the release page is therefore the binary
CI built from the tag, not one uploaded from someone's laptop.

## The hourly cron

Registered in `~/theseus/state/schedules.edn` as `gleamunison-release`, cron
`0 * * * *`, command-lane (no model in the loop — stdout is the command's or the
failure is). Delivery goes to the slysly topic.

An idle tick prints nothing and exits 0, so nothing is posted. A shipped
release posts the gate table and the release URL. A failed gate posts a terse
failure notice with the exit code; the full output stays in the run ledger.

### Why the lock

A cron fires whether or not the last run finished. Two overlapping runs would
bump the same version twice and lose one changelog section, so the script holds
`.git/ship_release.lock` (PID + start time, so a stale lock is legible). Past
two hours the holder is presumed dead — a release takes minutes, and a crashed
run must not wedge the cron forever.

## Two gate-ordering traps, both found by rehearsal

- **`escript` must run before `real-levels` and `artifact`.** Those two probe
  `./gleamunison_escript`, which is gitignored: it exists in a maintainer's
  checkout and not in a fresh clone. Probe-first passes here and fails on every
  clone.
- **Shell scripts go through `bash`.** `scripts/test_artifact.sh` is committed
  mode 644, so a bare invocation is "Permission denied" on a fresh clone.

Both are the same lesson: order the gate table for a clone, not for the laptop
that has been building in place for weeks. A rehearsal against a throwaway clone
plus a throwaway bare remote plus a stub `gh` catches this class of bug in about
four minutes, without touching the real repo or the real GitHub.

## Things this deliberately does not do

- **No patch or major bumps.** Minor only, and the cron stops if a version needs
  a different shape.
- **No changelog editing by hand.** If a commit subject is not a good changelog
  line, fix the subject.
- **No `--force` in the cron.** Idle ticks are supposed to be silent.
- **No bypass of a red gate.** There is no flag that skips a gate; a broken
  release is worse than a late one.
