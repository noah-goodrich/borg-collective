# Nanoprobes, drones and bounded termination

Rules moved verbatim from the top-level CLAUDE.md.

- **Nanoprobe orchestrator (drones vs nanoprobes)**: drones are persistent devcontainers (long-lived,
  one per repository); nanoprobes are ephemeral Claude Code subagents (`agents/borg-nanoprobe.md`)
  spawned by the orchestrator via the Agent tool with subagent_type `borg-collective:borg-nanoprobe` (do not pass model, effort or background; the agent frontmatter sets them) (no harness worktree
  isolation — `isolation: worktree` caused hard failures when the orchestrator CWD is not a git
  repo). **Nanoprobes manage their own git worktrees** when the orchestrator supplies a branch name:
  `git -C <repo_path> worktree add ~/.local/state/borg/worktrees/<repo>/<slug> -b <branch>`.
  All work and commits happen inside the worktree; on completion the nanoprobe removes it so the
  repo stays clean. `borg reap-worktrees` auto-cleans stale borg worktrees (merged branch or older
  than `BORG_REAP_STALE_HOURS`). Worktrees live under `~/.local/state/borg/worktrees/` (NOT inside
  `.borg/`, which is reserved for user checkpoints).
  The Queen session never edits repository files — it briefs, spawns, monitors, and synthesizes.
  Lifecycle is logged by `hooks/borg-nanoprobe-log.sh` (a `SubagentStop` hook) which appends one
  JSONL line per completion to `~/.config/borg/agents.jsonl` (`id`, `agent_type`, `transcript_path`,
  `summary` from `last_assistant_message`, hard-coded `status: "completed"`, `finished_at`, `cwd`).
  Claude Code internal agents (empty `agent_type`) are skipped by the `".+"` matcher and an in-hook guard.
  Inspect runs with `borg nanoprobes` (alias `np`) and pull transcripts with
  `borg nanoprobe-log <id-prefix>`. Claude Code loads the agent from the borg-collective plugin as
  `borg-collective:borg-nanoprobe`; `borg setup` removes the legacy `~/.claude/agents/` copies. For Cortex
  Code, `borg setup` installs every `agents/*.md` into `~/.snowflake/cortex/agents/` with its name rewritten to
  the same `borg-collective:borg-nanoprobe` (Cortex registers an agent under its exact `name:` and has no plugin
  namespace), so one name works in both CLIs. Cortex needs one-line `description:` values and full `model:` ids;
  `tests/agent_frontmatter.bats` pins both. Cortex ignores `effort:`: its subagents run at the session's effort
  (docs/agent-routing.md, "Cortex Code").
- **drone exec in a worktree** (#520): a nanoprobe verifies its worktree through the container with `drone exec <repository> --worktree <worktree> -- <cmd>` (or a cwd under `~/.local/state/borg/worktrees/<repo>/`). `--worktree` must name a directory under the worktree root. The generated compose (borg service) mounts the main checkout and `${XDG_STATE_HOME:-${HOME}/.local/state}/borg/worktrees/<repo>` at their host paths, so the worktree's `.git` file (an absolute host path into the main `.git/worktrees/`) resolves inside the container. `drone exec` probes that both are visible and fails loud when not; the nanoprobe then reports "could not verify" and never falls back to the host. An existing hand-written or older compose needs those two mounts added by hand (then `drone down` + `drone up`), see the migration list on the #520 PR. The same scaffold mounts the host's global `core.hooksPath` directory where the container's git expands it, so a push from the container runs the hooks (they were silently off before). Every `drone exec` also hashes the repository-root lockfiles (`poetry.lock`, `uv.lock`, `package-lock.json`, `yarn.lock`, `pnpm-lock.yaml` and the like) against the last synced hash under `~/.local/state/borg/lockfile-hashes/<repo>.hash`; a change runs `updateContentCommand` from `devcontainer.json` once before the command (no such command: one warning and the hash is recorded; a failed command stops the exec and is retried). The first exec for a repository only records a baseline. The hash covers the main checkout the container installed from, not the worktree's lockfile.
- **A PR adds its own stack row**: when a brief names a stack manifest (a file under `.stacks/`), the PR adds its own row in the same PR with `python3 -m borg_core.manifest.cli add-row` (`--name`, `--ref`, `--why`, `--status`), because `/borg-link-up` cannot do it for a nanoprobe: it needs a plan slug and a PR on the current branch, and nanoprobe worktrees never run it. A stack whose PRs skip this stays at zero rows and `borg link` shows nothing for the directive. The orchestrator adds the manifest name to every brief.
- **Bounded termination (agent loops)**: when fanning out nanoprobes or running any retry/until
  loop, set an explicit ceiling (max spawns / max iterations) up front and stop when hit. Never
  rely on judgment to exit loops — explicit stopping conditions only (e.g., `MAX_RETRIES=3`
  declared before the loop; hard-stop with a failure summary when reached).
- **Auto mode checks edits to hook scripts (Claude Code 2.1.346).** In auto mode, Claude's edits to a script that a registered PreToolUse or PermissionRequest hook runs (every file under `hooks/` that `scripts/build-plugin.sh` wires) are now checked by the auto-mode classifier, so a worker editing one may be held or denied where an edit to ordinary source is not. Edit them in your worktree through Edit or Write, never through a Bash redirect or `sed -i` to get past a hold, and never in the installed copy (`~/.claude/hooks`, the plugin cache). If an edit is held, report it as a blocker. Unverified: the classifier's exact criteria; no borg flow has been seen held yet.
