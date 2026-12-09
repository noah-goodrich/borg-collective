# Brief: Claude-native features vs bespoke borg tooling

Filed 2026-12-03 by the Queen (session `borg-queen`) for Noah. Copy this file into your research directory as the scope record.

## Ask (Noah's words)

> Open a /research-tools:research thread on Claude Ship and the other new claude features available. Where can we replace the existing bespoke tools with standard claude tools? Where can we refactor to extend the new claude tools with our needed bespoke customizations? Where should we just stick with what we have and continue to build that out rather than using claude's new features? And look at all Claude features and validate that by the end of the process we have a review of, tests for, and recommendations/decisions for each.

## Mode

Decision-design (the Queen already printed `Mode: decision-design`). Print your own Mode line, then go.

## Completeness contract

- The denominator is EVERY current Claude Code and Claude platform feature as of 2026-12-03, cited to official docs, the Claude Code changelog or release notes. Find out what "Claude Ship" is first; it is not in the seed list.
- Each feature gets one row: what it is (cited), the borg component it overlaps (or none), a review, a test (a concrete probe, eval or command that would confirm the call), and a decision: replace / extend / keep / not-applicable, with a one-line reason.
- Group the rows as Replace, Extend (refactor borg to sit on the native feature) and Keep (keep building borg's own).
- End with a completeness check: inventory rows == decision rows, no blank cells.

## Seed list (visible in a Claude Code session on this machine today; not the full inventory)

- Agent tool subagents: custom agent types, model/effort frontmatter, background, `isolation: worktree|remote`, fork
- Workflow tool (multi-agent scripts, phases, resume) and /workflows
- SendMessage, ListAgents, cross-session messaging, Remote Control, cloud sessions
- Skills, plugins, marketplaces, `claude plugin eval`, /skill-doctor
- Hooks: SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, Stop, SubagentStop, SessionEnd
- Auto-memory (memory dir with MEMORY.md index)
- /usage "What's contributing to your usage?" panel, /cost
- /loop, ScheduleWakeup, Monitor, CronCreate, /schedule cloud routines, RemoteTrigger
- Artifacts (published pages, runtime capabilities, shared db), Claude Docs connector
- /code-review (levels, `ultra` cloud review), /simplify, /security-review
- Plan mode, EnterWorktree / ExitWorktree, AskUserQuestion with previews
- PushNotification, Claude in Chrome, computer use
- Managed Agents, Claude Agent SDK, Claude Tag (Slack)
- session-report, fewer-permission-prompts, claude-automation-recommender
- Settings: permissions, model and effort, statusline, keybindings

## Prior work (D1, catalog then quarantine)

- Repo: this worktree, `/Users/noah/.local/state/borg/worktrees/borg-collective/research-claude-native` (branch `docs/research-claude-native-vs-bespoke`, from origin/main).
- Read for the catalog: `CLAUDE.md`, `docs/agents/implemented.md`, `docs/agents/commands.md`, `docs/agents/nanoprobes.md`, `docs/agent-routing.md`, `agents/*.md`, `skills/*/SKILL.md`, `hooks/`, recent directives (`docs/plans/directives/2026-11-27-lean-agent-waves.md`, `2026-12-03-usage-panel-fixes.md`).
- Related earlier research, reuse rather than redo: `docs/research/2026-07-30-competitive-refresh`, `2026-08-31-plugin-coexistence`, `2026-09-03-harness-token-efficiency`, `2026-09-10-cross-machine-messaging`, `2026-10-30-evals-hillclimbing`.
- Delegate the catalog read to an agent (borg-scout or a research analyst); do not read the repo in the main loop.

## Constraints

- Cost: the main loop is the expensive part (see the 2026-12-03 usage directive). Delegate reads, keep the main loop to synthesis, cap D2 at 4 tracks.
- One thread: this session does only this research. When the PR is open, run /borg-link-up and stop.
- The repo is PUBLIC: no private repository or org names (say "a drone project"), no secrets or infra detail.
- Decisions only Noah can make go through AskUserQuestion.
- Output: `docs/research/2026-12-03-claude-native-vs-bespoke/recommendation.md` with the per-feature table, under the Reading-Deliverable Standard. Commit, push, open a docs PR (body one line per paragraph, ending with `🤖 Generated with [Claude Code](https://claude.com/claude-code)`). Do not merge.
- When the PR is open, SendMessage to `borg-queen` with the PR number and the replace/extend/keep counts.
