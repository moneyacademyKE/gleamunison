# Housekeeping pass — 2026-12-06

**Repo:** `~/gleamunison` (github.com/moneyacademyKE/gleamunison)
**Starting point:** `9796437` (the CI-green fix commit from the prior session)
**Ending point:** `02571a3`, pushed, CI run [47692066935](https://github.com/moneyacademyKE/gleamunison/actions/runs/47692066935) — **all 8 jobs success**
**Suite:** 874 Gleam tests, playbook 930 passed / 0 failed / 242 excluded

Three items were left open at the end of the last session. All three are now
closed, and closing them surfaced a fourth that was worse than any of them.

---

## 1. The tracked escript was not just untidy — it was 17 versions stale

The prior note said `gleamunison_escript` was tracked and dirtied the tree on
every build. True, but that understates it. Checked properly:

```
git log -1 --format='%h %ad %s' --date=short -- gleamunison_escript
2319976 2026-08-14 release: v3.11.0 - Native ...
```

The committed artifact is from **v3.11.0**. The tree is at **v3.28.0**. And it
is not merely old — it is old enough to predate the `version` command:

```
$ git show HEAD:gleamunison_escript > /tmp/e && chmod +x /tmp/e && /tmp/e version
Unknown command: 'version'. Try: server, r...
```

`scripts/test_artifact.sh` reads the expected version out of `gleam.toml` and
compares it against what the binary reports. So on a **fresh clone, before any
build**, the artifact contract fails:

```
$ git clone <repo> /tmp/g && cd /tmp/g && bash scripts/test_artifact.sh
artifact_version=Unknown command: 'version'...   exit=1
```

CI never caught this because `test.yml` runs `./build_escript.sh` before the
contract, which overwrites the stale file with a fresh one. The stale copy was
only ever visible to a human who cloned and ran the contract first — i.e. the
one path CI structurally cannot cover.

**Decision:** untrack it. It is a build product, and a reproducible one —
verified by building twice and comparing:

```
build1=ee069647003c8f1248760c17c7c058da5302ecd063c0d1a758d836a52bbcac18
build2=ee069647003c8f1248760c17c7c058da5302ecd063c0d1a758d836a52bbcac18
REPRODUCIBLE: identical
```

Nothing in the repo reads the committed copy: no workflow, no script, no doc
references a prebuilt binary, and `README.md`'s quick start already builds it
first. `.gitignore` now carries the file with a comment explaining the freeze,
so the next person to wonder why it is not tracked gets the story instead of a
bare pattern.

**Verified after the change**, on a fresh clone:

- `git ls-files | grep gleamunison_escript` → only `build_escript.sh`,
  `docs/BUILD_ESCRIPT.md`, the ADR, and `scripts/test_artifact.sh`; the binary
  itself is gone.
- Contract with no build → `exit=127`, file not found. Loud and immediate,
  which is the honest failure: you were told to build.
- Build then contract → passes.
- `git status --porcelain` after a build → **clean**. The recurring dirty tree
  is gone.

## 2. Two guards existed on disk that nothing invoked

`scripts/verify_real_levels.clj` was added last session to catch the exact
drift that broke the gate — the hand-maintained `real-levels` set in
`run_playbook_tests.clj` disagreeing with what the binary actually accepts.
But it was not wired into any workflow, so the guard that existed specifically
to prevent a silent drift could itself silently stop running. That is the same
failure mode one level up.

`scripts/test_ci_contract.clj` had **no caller at all** — not in CI, not in a
Makefile, not in another script. It asserts the shape of `publish.yml`
(`test-workflow-diff-check-is-strict`, `test-workflow-runs-lsp-stdio`, and
others all PASS when run by hand) and had been passing into the void.

Both are now steps in the `release-gates` job of `test.yml`, each with a
comment naming the bug it exists to prevent. The workflow YAML was re-parsed
after the edit to confirm it is still valid and that the steps landed in the
intended order.

## 3. Stale claims in the docs

- `README.md` claimed **852 tests**; the suite is **874**. Corrected.
- `README.md` placed the factory acceptance proof at **v3.25.0**. The witness
  commit `5746656` had `version = "3.24.0"` in `gleam.toml`. Corrected, with
  the growth to 874 stated separately so the witness date and the current
  count are not conflated.
- The playbook step comment in `test.yml` said **946 examples** and did not
  mention the policy layer at all. Actual: 930 passed, 242 excluded. Corrected
  to state both numbers, because "946" implied everything ran.

## 4. What is deliberately *not* changed

The 52 `src/m_*.erl` genesis modules stay where they are. They are not
generated output that leaked into `src/` — `docs/genesis-modules.md` documents
them as checked-in genesis implementations with a purpose, `test/loader_availability_test.gleam`
imports `gleamunison/genesis`, and `gleam build` and `gleam format --check`
are both clean with them present. Moving them would be a large refactor
justified by nothing but appearance. The prior note flagged them as looking
like build output; they are not, and the doc was right there saying so.

---

## Verification receipt

Run from `/Users/moe/gleamunison` on `02571a3`, after the commit:

| Gate | Command | Result |
|---|---|---|
| Build | `gleam build` | exit 0, no warnings |
| Tests | `gleam test` | exit 0 — **874 passed, no failures** |
| Format | `gleam format --check src test` | exit 0 |
| Escript | `./build_escript.sh` | exit 0, byte-reproducible |
| Artifact contract | `bash scripts/test_artifact.sh` | exit 0 |
| Playbook | `bb scripts/run_playbook_tests.clj` | exit 0 — 930 passed, 0 failed, 242 excluded |
| Level drift guard | `bb scripts/verify_real_levels.clj` | exit 0 |
| CI contract | `bb scripts/test_ci_contract.clj` | exit 0, all checks PASS |
| Release contract | `bb scripts/test_release_contract.clj` | exit 0 |
| Upgrade/rollback | `bb scripts/test_upgrade_rollback.clj` | exit 0 |

CI on the pushed commit: **8/8 jobs success**.

## Residual risk

1. **`verify_real_levels.clj` is a guard, not a fix.** It makes the drift
   loud; it does not remove the hand-maintained list. The structural fix —
   deriving `real-levels` from the binary at runtime instead of hard-coding it
   — is still the better design and still unbuilt.
2. **The stale-artifact class is not guarded.** Nothing prevents a future
   commit from re-adding a build product to git. A one-line check in
   `test_ci_contract.clj` asserting the escript is untracked would close it.
3. **The README number will rot again.** No test asserts the documented test
   count matches reality; 852 was wrong for an unknown number of releases.
4. **`playbook_policy.clj` fingerprints can go stale.** Exclusions are pinned
   to source fingerprints, so a rewrite expires them — good — but nothing
   fails when an exclusion is never revisited. Level 50's 34 unexecutable
   cases are parked, not solved.
