# Workspace cleanup — 2026-12-07 (EAT)

Scope: hygiene only. No production logic changed. Every claim below was
observed, not inferred.

## Final state

| Surface | Before | After |
|---|---|---|
| `git status` | 1 tracked build artifact dirty | empty |
| Local branches | 12 (9 merged, 3 stale) | `main` only |
| Stashes | 0 | 0 |
| Linked worktrees | 6 | 1 (`~/gleamunison`) |
| `build/*.log` scratch files | 13 | 0 |
| Stray dirs | `test_pd/` (empty) | removed |
| `gleam test` | — | 876 passed, 0 failures, exit 0 |
| `gleam build` | — | Compiled, exit 0, no warnings |
| `gleam format --check` | — | exit 0 |
| `run_playbook_tests.clj` | — | 930 passed, 0 failed, 242 excluded, exit 0 |

## What was removed, and why it was safe

### 1. Six linked worktrees (5 were gleamunison)

`git worktree list` showed five `gleamunison` checkouts under
`~/.opencrabs/state/dep-scan/worktrees/<date>/gleamunison`, created by the
dependency-scan runs between 2026-11-28 and 2026-12-03. All five were on
`main` at stale commits with a dirty `gleamunison_escript` — the artifact we
untracked earlier. `git worktree remove --force` reclaimed them.

Note: the parent `<date>/` directories still exist and are **not** junk —
they hold worktrees for aarondb, bankai, moecap, rotarynairobis and others.
Only the gleamunison checkouts were removed. No byte figure is claimed for the
reclaimed space; the sizes were not captured before removal and inventing one
would be a lie.

### 2. Nine local branches

Eight were already merged into `main` and carried no unique patch
(`git branch --merged`, then `git branch -d`). The ninth,
`release/v3.22.0`, was **not** an ancestor of `main` — but its two commits were
release plumbing, not lost work:

- the tag `v3.22.0` (35c8cf8) **is** an ancestor of `main`
- `CHANGELOG.md` already contains the v3.22.0 section (line 339)
- the only code delta was a `gleam format` reflow of `cli_llm.gleam`
  (argument indentation, no semantic change) plus `gleam.toml` version
  `3.22.0` → `3.28.0`, which is the *later* value on `main`

Verified with `git cherry` and per-file `git diff` before deletion, so nothing
unique was dropped.

Also deleted: `dep-scan/2026-11-27-1352` and `fix/component-audit-2026-10-24`
after `git cherry` showed their patches were already represented on `main`.
Their remote counterparts are untouched.

### 3. Scratch logs

13 `build/bk*.log` files (472K) left over from the session's check runs. All
were gitignored; deleted, build still compiles clean.

### 4. `test_pd/`

An empty directory at repo root with no reference anywhere in the tree.
`rmdir` only — it was empty, so nothing could be lost.

## Deliberately NOT removed

- **`note.txt`** — I nearly filed this as junk (two lines: `line1`, `line2`).
  It is a *fixture*: playbook Level 98 does `(file-read "note.txt")` and passes
  because the file is there. Tracked, load-bearing, left alone.
- **`src/m_*.erl` (52 files)** — checked-in genesis modules, documented in
  `docs/genesis-modules.md`, imported by `test/loader_availability_test.gleam`.
  Not generated output. Already corrected in the previous report.
- **`gleamunison_escript`** — rebuilt and gitignored; reproducible byte-for-byte
  from `./build_escript.sh`.
- **Remote branches** (`origin/feat/*`, `origin/dep-scan/*`) — deleting these is
  a destructive act on shared state. Flagged, not performed.

## Residual state worth a decision

**Three commits on `main` are not on `origin/main`:**

```
da2d05d fix(observability): read failures surface as unknown, not healthy zeros (bk-497d)
b6b29f7 refactor(observability): saturation limits delegate to owner accessors (bk-5c91)
7f404ab fix(llm_controls): rename deprecated string.byte_size to code_unit_size
```

The working tree is clean and locally green, but these three have never been
seen by CI. That is the same shape as the 85-commit drift flagged on 2026-12-06,
just smaller. They need a push, not a cleanup.

**Two open items from earlier reports, unchanged:**

- `scripts/verify_real_levels.clj` is now wired into `release-gates`, but the
  hand-maintained `real-levels` set in `run_playbook_tests.clj` is still manual.
- HTTP tests bind fixed ports `18_100`–`18_107`. The macOS flake on `f99f7a4`
  was a port collision, not a logic bug. Reruns mask it; a port allocator
  would fix it.

## Verification commands

```sh
cd ~/gleamunison
git status --porcelain -uall      # empty
git branch                        # * main
git worktree list                 # only ~/gleamunison
gleam build                       # exit 0
gleam format --check              # exit 0
gleam test                        # 876 passed, 0 failures
bb scripts/run_playbook_tests.clj # 930 passed, 0 failed, 242 excluded, exit 0
```
