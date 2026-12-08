# Directive: Derive, don't store — the board reads git and tmux at render time
*Filed: 2026-12-02 · Status: Accepted 2026-12-02 · Owner: Noah · Seed: Plan A of `2026-12-02-borg-truth-seeds.md` (Queen artifacts)*

**tl;dr** — The 2026-12-02 audit found the Queen page wrong on status, order and activity because borg copies facts that git and tmux own into up to three stores and never refreshes them. Compute those facts at read time from their owners, keep only what no other system knows, and retire the copies in three PRs: expand, migrate, contract.

- Plan-slug: `2026-12-02-derive-dont-store`

## Problem

Re-verified 2026-12-02 against `dd2372a` (main after a 26-commit fast-forward):

- **Every open session reads idle.** The Stop hook (`hooks/borg-link-up.sh`) writes `status = "idle"` and `last_activity = now` at the end of every turn. The only liveness check, `window_is_live` in `borg_core/link/core.py`, matches tmux window names, which drift (`kypr` vs `keypai`), and it feeds only `reap_overlay`. Nothing on the page says a session is open.
- **The board is oldest first.** `repository_sort_key` sorts `last_activity` ascending, a parity port of the old jq; `nextpick/core.py`'s `work_items` does the same as its last key.
- **A null beats a real date.** `overlay_state` merges `{**entry, **state}`, so a legacy `<repo>/.borg/state.json` seeded with nulls overwrites the registry's real date. That is why data-slas reads "never" against a registry value of 2026-04-14. The 2026-09-28 state audit moved state machine-local; `read_state` still falls back to the legacy file, so that move stopped at expand.
- **Dirty is unseen and stale.** `has_uncommitted_changes` is set only at turn end, excludes untracked files, and has one reader: the arrival brief (`arrival.py`). The page never shows it. dbt main had 21 dirty files and snowflake-permissions main 36 while the flags said clean.
- **The checkpoint sweep counts as activity.** `_run_sweep` in `bin/borg-usage-watch` sends `/borg-link-up` to every Claude pane; each turn ends in the Stop hook's `now`.
- **Tests pin shape only.** `test_screen_contract.py` builds synthetic rows; no test compares the page to a real git repo or tmux listing.

**Corrections to the seed.**
- `last_activity` is still written to the registry, at `borg add` and `borg scan` only (`_borg_scan_source`, `cmd_scan`, `borg_core/registry/core.py`), seeded from transcript mtime and never refreshed.
- The seed's step 1 counts the newest checkpoint as activity while step 3 says the sweep must not count. The sweep's job is writing a checkpoint, so both cannot hold without a marker.
- The seed's cache key (`.git/index` and `logs/HEAD` mtimes) misses an edit to a tracked file, which touches neither.

## Solution

**One owner per fact.**

| Fact | Owner | Read |
|---|---|---|
| branch | git | `HEAD` file, no fork |
| last touched | git + checkpoints | `logs/HEAD`, ckpt dir |
| dirty count | git | 1 `git status`, repo scope |
| session open | tmux | `list-panes`, 1 fork |
| active / waiting | hooks | central state |
| path, pinned, notify | registry | unchanged |

- **Last touched** is the newer of the newest HEAD reflog entry and the newest checkpoint in the row's own `.borg/checkpoints/` that lacks the `<!-- borg:auto-checkpoint -->` marker, timed by its filename (a pull rewrites mtimes). `--json` and the repository page label the source (`commit` or `checkpoint`).
- **Dirty** is `git --no-optional-locks status --porcelain`, every line counted, untracked included. It runs in repository scope only: the repository page, the arrival brief and repository-scope `--json`. A non-git path reads "not a git repo".
- **Status** comes from one `tmux list-panes -a` call (it replaces `list-windows`). A pane belongs to the registered path with the longest prefix of its `pane_current_path`. One `borg_core` predicate defines an agent pane: `claude`, `cortex`, or Claude's semver process name.

| Live agent pane | Hook state | Word |
|---|---|---|
| no | any | idle |
| yes | waiting | waiting |
| yes | active | active |
| yes | anything else | open |

Rank becomes waiting < active < open < idle, newest first within a rank.

**Three slices, each its own PR.**
- **S1 — expand.** A pure deriver plus an I/O shell (clean-arch Domain list). `borg link`, `nextpick` and the arrival brief read derived values; `open` joins `STATUS_WORDS`; pane liveness replaces `reap_overlay` on the read path. Every zsh reader of the stored fields (`cmd_ls`, `cmd_status`, `_borg_do_switch`, `cmd_next`, `cmd_tidy`, `_borg_orchestrator_context`, `lib/desktop.zsh`, the `lib/registry.zsh` overlay mirror) is routed through the deriver or deleted as dead. The truth test lands here.
- **S2 — migrate.** Stop the writes: `last_activity` and `has_uncommitted_changes` in the Stop, SessionStart and notify hooks; `borg_registry_set_status`'s timestamp; the add/scan/setup seeds; the zsh status reaper's write. The sweep sends `/borg-link-up` with an argument that stamps the auto-checkpoint marker. Plugin release.
- **S3 — contract.** `borg tidy --stale-state [--dry-run]`, backed up like `--cairn-leftovers`: strips the three fields from registry entries, removes legacy `<repo>/.borg/state.json` files git does not track, and removes central `projects/<key>` entries for unregistered paths. `read_state` and every direct reader drop the legacy path. `docs/state-census.md` updated. Also deleted: the read-path reap helpers S2 left with no production caller (`borg_registry_with_state`, `borg_reap_overlay` and both `_borg_live_windows` in `lib/`; `_borg_should_reap` in `lib/reaper.sh`; `reap_overlay`, `should_reap`, `window_is_live` and `apply_reap` in `borg_core/link`) with their tests.

## Acceptance criteria

- [ ] **AC1 — Dirty from git.** The repository page, the arrival brief and repository-scope `borg link --json` report a count equal to `git status --porcelain | wc -l` for that path at render time; a non-git path reads "not a git repo", never 0.
  - Verify: `borg link <repo> --json` vs `git -C <path> status --porcelain | wc -l` on dbt and snowflake-permissions; truth-test cases.
  - Evidence: `pytest:borg_core/link/test_truth.py`
- [ ] **AC2 — Open regardless of window name.** A row whose path holds a live agent pane shows `open` (or `active`/`waiting` per the hook), whatever the window is named; with no live pane it shows `idle` whatever a hook last wrote.
  - Verify: truth-test case with a mismatched window name; live `tmux list-panes -a -F '#{pane_current_path} #{pane_current_command}'` agrees with the board.
  - Evidence: `pytest:borg_core/link/test_truth.py`
- [ ] **AC3 — Newest first.** The board and WAITING ON YOU order newest first within each status rank, on derived last-touched.
  - Verify: truth-test case.
  - Evidence: `pytest:borg_core/link/test_truth.py`
- [ ] **AC4 — One owner per fact.** After S3 no registry entry holds `status`, `last_activity` or `has_uncommitted_changes`; central state holds only hook-owned facts (last hook event, `waiting_reason`, `notify_origin`, `claude_session_id`); nothing reads or writes the legacy `<repo>/.borg/state.json`; `docs/state-census.md` matches.
  - Verify: `jq '[.repositories[] | keys[] | select(. == "status" or . == "last_activity" or . == "has_uncommitted_changes")] | length'` on the registry is 0; `grep -rn "\.borg/state.json"` over `borg_core lib hooks bin borg.zsh` finds no reader; `tests/state_census.bats` passes.
- [ ] **AC5 — A sweep is not activity.** A usage-watch sweep leaves every row's last-touched unchanged.
  - Verify: truth-test case writes a marked checkpoint and runs the Stop hook, then compares last-touched before and after.
  - Evidence: `pytest:borg_core/link/test_truth.py`
- [ ] **AC6 — Truth test and regression.** `borg_core/link/test_truth.py` builds real temporary git repos (clean, dirty, untracked-only, no commits, not a repo), a fake pane listing and stale state files that claim the opposite, and asserts AC1–AC3 and AC5 plus "never" only when there is no git history and no checkpoint. It runs in `make test`, is shown red on `dd2372a` in S1's PR, and is green after. `make test` and `make lint` pass; the Queen `--local` fork pin stays `[]`; the repository-scope pin grows by exactly one `git status` argv; `test_screen_contract.py` stays green.
  - Verify: CI; the red run on `dd2372a` quoted in the S1 PR body.
  - Evidence: `pytest:borg_core/link/test_truth.py`

## Non-Goals

- **No dirty column on the Queen board.** Decided 2026-12-02: it breaks the zero-fork pin and the page layout.
- **No worktree discovery or cleanup.** Unregistered worktrees on the board belong to Plan B.
- **No external-source staleness.** Jira, GitHub, Notion and Slack belong to Plan C.
- **`active` keeps today's meaning.** Making it mean "the model is working now" needs a UserPromptSubmit write; follow-up.
- **The duplicate `claude_session_id`, `waiting_reason` and `notify_origin` copies stay.** Only the three fields above are retired.
- **The four standalone fixes ship on their own.** AC3 guards the sort fix and does not own it.
- **No cache for git.** Dirty runs once per repository-scope render.

## Alternatives Considered

- **A refresher that rewrites the stores from git on a timer.** Rejected: a fourth writer to the same fields, stale between runs. The copy is the bug.
- **The seed's mtime-keyed cache.** Rejected: an edit to a tracked file changes neither key, so it serves "clean" for a dirty tree.
- **Fix window-name drift and keep matching by name.** Rejected: names drift by design (short names, `borg window` renames). The path is the identity.
- **Re-key hook state by session id (seed step 2).** Deferred: dropping state without a live pane at read time gets the same result with no schema change.
- **Dirty on the Queen board, in parallel.** Measured 0.35s over 39 repos with `-P 8` (0.90s serial). Rejected by Noah for the zero-fork pin and layout.
- **Last touched from transcript mtime.** Rejected: the sweep writes the transcript too, and Cortex keeps its sessions elsewhere.

## Risks

- **A missed zsh reader shows "never" after S3.** S1's PR lists every reader found by `grep last_activity`; S3 ships only when that grep finds no reader.
- **Pane matching.** Three predicates disagree today (`borg_tmux_agent_pane`, `_claude_panes`, `_cortex_panes`); nested worktree paths need longest-prefix.
- **Index lock.** A plain `git status` can take `index.lock` under a live session's commit; `--no-optional-locks` is required.
- **Tracked legacy state.** A repo that commits `.borg/state.json` would get a diff from tidy; tidy skips tracked files and reports them.

## Ship definition

Each slice: PR → CI green → `/borg-verify` PASS → merged. S2 changes hooks and `bin/borg-usage-watch`, so it ships with a plugin release (`scripts/build-plugin.sh`, `claude plugin update`). CLI changes are live from source.

## Timeline

Three sessions of 2–3 hours. S1 is the largest: the deriver, the truth test and about eight zsh readers.

## Decisions (answered by Noah 2026-12-02)

- Dirty shows on the repository page, the arrival brief and repository-scope `--json`; the Queen board is unchanged.
- The count is every porcelain line, untracked included.
- Last touched is the newer of git and an unmarked checkpoint, labelled by source.
- The status word for a session at its prompt is `open`.
