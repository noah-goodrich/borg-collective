# T3: Extensibility limits of Claude Code primitives

Track T3 of the 2026-12-03 claude-native-vs-bespoke study. Question: for each Claude Code primitive, what can be built on, what are the documented limits, what breaks, and how portable is it to Cortex Code CLI (CoCo) and other harnesses.

Sources: official Claude Code docs (code.claude.com, as of 2026-12-03), the Claude Code changelog cited as `changelog 2.1.NNN`, GitHub issues on anthropics/claude-code, Snowflake Cortex Code docs, and OpenAI Codex / Gemini CLI docs. Issue states were read on the issue page where marked "read"; others come from search snippets and are marked "snippet".

## Summary

| Primitive          | Cortex  | Survives end |
|--------------------|---------|--------------|
| (a) Hooks          | partial | config yes   |
| (b) Plugins        | partial | yes          |
| (c) Skills         | partial | yes          |
| (d) Subagents      | partial | defs yes     |
| (e) Workflow tool  | no      | no           |
| (f) Auto-memory    | no      | yes (local)  |
| (g) Scheduling     | no      | varies       |
| (h) Messaging      | no      | no           |
| (i) Usage / cost   | no      | partial      |
| (j) Code review    | no      | cloud yes    |
| (k) Headless / SDK | no      | n/a          |

- "partial" means CoCo reads the same files from the `.claude/` paths, but with a narrower contract (fewer events, fewer frontmatter keys).
- "no" means CoCo has no equivalent, or has a separate one with a different contract.

## (a) Hooks

Extension points
- 34 events, from SessionStart to SessionEnd, including PreToolUse, PermissionRequest, PostToolBatch, SubagentStart/Stop, TaskCreated/Completed, WorktreeCreate/Remove, FileChanged, CwdChanged, Pre/PostCompact, Pre/PostModelSwitch and MessageDisplay. Source: https://code.claude.com/docs/en/hooks.md
- Five handler types: command, http, mcp_tool, prompt and agent. "Agent hooks are experimental and may change." (hooks.md)
- PreToolUse can return `permissionDecision` allow/deny/ask/defer. `additionalContext` is injected wrapped in a system reminder. (hooks.md)
- "Hooks from settings files, managed policy settings, and plugins also run inside subagents." (hooks.md)
- Hooks receive `CLAUDE_CODE_MESSAGING_SOCKET` and `CLAUDE_CODE_MESSAGING_TOKEN`, so a hook can post into its own session. Source: https://code.claude.com/docs/en/cross-session-messaging.md
- WorktreeCreate/WorktreeRemove can replace git logic for non-git VCS. Source: https://code.claude.com/docs/en/worktrees.md

Limits
- Output to context is "capped at 10,000 characters … The 10,000-character cap has no setting or environment variable to raise it." (hooks.md)
- "Exit code 1 without valid JSON output is a non-blocking error … To enforce a policy, use `exit 2`." (hooks.md)
- "On PreToolUse, a timed-out … hook doesn't block the tool call." Fail-closed needs `"onFailure": "block"`, which requires v2.1.295. (hooks.md)
- 16 events cannot block, including PostToolUse, SessionStart, SessionEnd, SubagentStart, FileChanged and StopFailure. (hooks.md)
- The `if` field is "best-effort, use the permission system rather than a hook to enforce a hard allow or deny." (hooks.md)
- "`SessionEnd` hooks share a 1.5-second budget", which can be raised to 60 seconds. (hooks.md)
- `transcript_path` "is written asynchronously and may lag the in-memory conversation." (hooks.md)
- Plugin hooks "fire on their events from then on. To limit when a hook runs, narrow its matcher." When two enabled plugins share a name, only one registers its hooks. Source: https://code.claude.com/docs/en/plugins/components.md
- Skill-scoped hooks are removed on /clear or /resume. (hooks.md)
- `${CLAUDE_PROJECT_DIR}` stays at the launch root inside a worktree; the `cwd` field follows the worktree. (worktrees.md)

Known issues
- https://github.com/anthropics/claude-code/issues/75972 (read). One unrecognized event name in a plugin `hooks.json` silently disabled every hook in the file. Closed; a maintainer said it was fixed in 2.1.257.
- https://github.com/anthropics/claude-code/issues/11939, https://github.com/anthropics/claude-code/issues/10997, https://github.com/anthropics/claude-code/issues/11509 (snippet). Plugin SessionStart hooks did not run for local or first-run marketplace plugins. Current state not verified.
- SessionEnd budget. Third-party trackers report plugin `"timeout"` values being ignored, and an env-var fix in 2.1.267/2.1.268 (e.g. https://github.com/codemie-ai/codemie-code/issues/715). I found no anthropics/claude-code issue; unverified.

Portability
- Cortex: partial.
  - Hooks are read from `.claude/settings(.local).json`, `~/.claude/settings.json` and `~/.snowflake/cortex/hooks.json`.
  - 11 events. "Only PreToolUse and PermissionRequest can block."
  - Handler types: command and prompt only.
  - Source: https://docs.snowflake.com/en/user-guide/cortex-code/extensibility
- CoCo 1.2.58 (Nov 30, 2026): "Hooks from repository settings and repository plugins now run only when the project is trusted." Source: https://docs.snowflake.com/en/user-guide/cortex-code/changelog
- Codex CLI has hooks (PreToolUse, PostToolUse, PermissionRequest, SessionStart, Stop and others) behind `features.hooks`. Prompt and agent handlers are parsed but skipped. Source: https://developers.openai.com/codex/hooks (snippet)
- Gemini CLI hooks use a different schema (e.g. `BeforeTool`). Source: https://github.com/google-gemini/gemini-cli/discussions/17790 (snippet). I did not read the official hooks reference.

Survives session end? The hook config does. Hook processes do not: SessionEnd has a 1.5 s default budget.

## (b) Plugins, marketplaces, plugin bin/, claude plugin eval

Extension points
- Components: skills, legacy commands, agents, hooks, monitors, output styles, themes, workflows, `bin/`, MCP, LSP and channels. (components.md)
- "Files in `bin/` at the plugin root are on the `PATH` of the Bash tool's shell while the plugin is enabled." (components.md)
- `${CLAUDE_PLUGIN_DATA}` survives plugin updates and is deleted on uninstall. Source: https://code.claude.com/docs/en/plugins/manifest-reference.md
- `userConfig` can be set non-interactively with `--config` or `claude plugin configure --values-stdin`. (manifest-reference.md)
- `claude plugin eval` (v2.1.269+, git 2.31+) has six grader types; four are free (regex, tool_used, tool_order, file_exists). Flags: `--threshold`, `--max-cost-usd` and `--json`. Exit 0 = pass, 1 = below threshold, 2 = partial. Source: https://code.claude.com/docs/en/plugin-evals.md

Limits
- "Plugin `bin/` directories come after the user's own PATH entries, so a plugin can't shadow `git`." (components.md)
- "claude.ai and Cowork don't install a plugin that has a top-level `bin/` directory." (components.md)
- The plugin path variables "aren't present in the environment of commands Claude runs through the Bash tool." (manifest-reference.md)
- `${CLAUDE_PLUGIN_ROOT}` changes on update: "Don't write state there". (manifest-reference.md)
- Plugin agents ignore `permissionMode`, `hooks`, `mcpServers` and `initialPrompt`. (components.md)
- A CLAUDE.md at the plugin root is not loaded. Paths that escape the root (`..`) don't load. Unknown top-level manifest keys are stripped. (manifest-reference.md)
- "`experimental` Object: Container for `themes`, `monitors`, and `evals`, whose manifest shape may still change." (manifest-reference.md)
- `engines` requires v2.1.323; v2.0.15 to v2.1.75 reject it as an unrecognized key. (manifest-reference.md)
- Monitors:
  - "plugin monitors don't start in non-interactive mode with the `-p` flag".
  - They run outside the sandbox.
  - Disabling the plugin doesn't stop a running monitor.
  - Source: components.md.
- `claude plugin eval` costs money: "Every eval run and every judge grader is a real model call on your account". It runs each case 3 times by default plus a no-plugin baseline arm. Its cases are not interchangeable with skill-creator `evals/evals.json`. (plugin-evals.md)
- A plugin-root `settings.json` is not documented on the manifest-reference page. Unverified.

Known issues
- https://github.com/anthropics/claude-code/issues/75972 (above), and https://github.com/anthropics/claude-code/issues/12634 (snippet). Adding `hooks/hooks.json` to an installed plugin is not picked up until reinstall.
- `changelog 2.1.323`: "Deprecated a plugin's `agent` setting: it still applies, and now warns at startup".
- `changelog 2.1.325`: "`pluginDigests` is deprecated and ignored".

Portability
- Cortex: partial. "CoCo accepts manifests at either `.cortex-plugin/plugin.json` or `.claude-plugin/plugin.json`" and discovers `.claude/plugins/`. Components: skills, subagents, slash commands, hooks and MCP. Source: https://docs.snowflake.com/en/user-guide/cortex-code/cortex-code-plugins
- That page does not document `bin/`, monitors, `userConfig`, `${CLAUDE_PLUGIN_ROOT}` or `experimental`. CoCo 1.2.46: MCP servers "from plugins or a Claude Code import, now start turned off". (CoCo changelog)
- No `claude plugin eval` equivalent found.

Survives session end? Yes: install state and `${CLAUDE_PLUGIN_DATA}` persist. Monitors do not.

## (c) Skills

Extension points
- "Claude Code skills follow the Agent Skills (https://agentskills.io) open standard … Claude Code extends the standard." Source: https://code.claude.com/docs/en/skills.md
- Claude-only frontmatter includes `when_to_use`, `arguments`, `disable-model-invocation`, `user-invocable`, `model`, `effort`, `context: fork`, `agent`, `background`, `hooks`, `paths` and `shell`. (skills.md)
- `!` shell injection; plugin skills are namespaced. (skills.md)

Limits
- Only name, description, license, compatibility, metadata and allowed-tools are portable. Other fields are a hard error on claude.ai and Skills API upload. (skills.md)
- The description plus `when_to_use` is truncated at 1,536 characters in the listing. "Keep SKILL.md under 500 lines." (skills.md)
- After compaction, re-attached skills keep their first 5,000 tokens each, within a 25,000-token combined budget. (skills.md)
- "Despite the name, a skill with context: fork doesn't run in a fork of the current conversation." (skills.md)
- "Claude Code applies a project skill's allowed-tools even in a -p run in a folder you've never trusted." (skills.md)
- A failing `!` command aborts the invocation. (skills.md)
- A scheduled /loop fire won't run a `disable-model-invocation` skill. Source: https://code.claude.com/docs/en/scheduled-tasks.md

Known issues
- `changelog 2.1.299`: "Changed skill and command loading: one whose file or folder name has hidden, direction-changing or blank-like characters, `<` or `>` is no longer offered until renamed".

Portability
- Cortex: partial.
  - Reads `.claude/skills/` and `~/.claude/skills/` as well as its own paths.
  - Documented frontmatter is name, description and tools.
  - Agent Skills is not mentioned.
  - Source: https://docs.snowflake.com/en/user-guide/cortex-code/extensibility
- Codex CLI: SKILL.md with name and description, in `.agents/skills` (repo) or `~/.agents/skills`. Source: https://developers.openai.com/codex/skills (snippet)
- Gemini CLI: SKILL.md in `.gemini/skills/` or `~/.gemini/skills/`. A file missing name or description is silently skipped. Source: https://github.com/google-gemini/gemini-cli/blob/main/docs/cli/skills.md (snippet)

Survives session end? Yes (files).

## (d) Custom subagents

Extension points
- Frontmatter: name, description, tools, disallowedTools, model, permissionMode, maxTurns, autoCompactWindow, skills, mcpServers, hooks, memory, background, omitClaudeMd, effort, isolation, color, initialPrompt and experimental.cacheTtl. Source: https://code.claude.com/docs/en/sub-agents.md
- Nesting goes "up to three layers below the main conversation"; "at least 20 subagents can run at once". Both are tunable by env var. (sub-agents.md)
- Agent memory lives at `~/.claude/agent-memory/<name>/` and the project and local equivalents. (sub-agents.md)
- `isolation: worktree`; WorktreeCreate hooks replace the git logic. (worktrees.md)

Limits
- "worktrees require a git repository; configure hooks to replace the git logic." Outside git: "Can only use --worktree in a git repository". (worktrees.md)
- The isolation check "covers the whole repository containing the directory you launched Claude Code from". The worktree is created under the launch repo's `.claude/worktrees/`. A WorktreeCreate hook directory inside another repo is refused. The result is one repo per isolated agent. (worktrees.md)
- The worktree branches from the default branch, not the parent's HEAD, unless `worktree.baseRef: "head"` is set. (worktrees.md)
- Command-shape check: "You can't turn this check off." `cp` and redirects into the main checkout are not caught. (worktrees.md)
- Worktrees from `-p` runs are not cleaned up. Gitignored files are not copied unless listed in `.worktreeinclude`. Teammates ignore isolation. (worktrees.md)
- Background subagents "run with a smaller built-in tool set". (sub-agents.md)
- Fork mode is on by default from v2.1.302. "While fork mode is on, Claude also can't wait for a subagent other than web-fetch." "A fork can't spawn further forks." (sub-agents.md)
- Agent memory has no effect when auto memory is off. (sub-agents.md)

Known issues
- https://github.com/anthropics/claude-code/issues/83454 (read): "it creates a git worktree of the repo my main session is running in — not the repo the sub-agent's task actually needs". Filed on 2.1.220; closed as stale with no maintainer comment.
- https://github.com/anthropics/claude-code/issues/48927 (read): parallel worktree cleanup destroyed `.git/` (2.1.109). Closed as stale; no fix cited.
- https://github.com/anthropics/claude-code/issues/34886 (snippet): request for a non-git fallback, closed as not planned. Related: https://github.com/anthropics/claude-code/issues/31819
- https://github.com/anthropics/claude-code/issues/68214 (snippet): git detection is cached at session start.
- https://github.com/anthropics/claude-code/issues/60131 and https://github.com/anthropics/claude-code/issues/55387 (snippet): repos with submodules fail with "not-a-git-repo".
- `changelog 2.1.210`: fixed isolated subagents "being able to run git-mutating commands against the main repo checkout".
- `changelog 2.1.325`: isolated agents are now refused `git bisect run`, `git maintenance` and `scalar` set-up commands.

Portability
- Cortex: partial.
  - Reads `.claude/agents/` and `~/.claude/agents/`.
  - Frontmatter: name, description, tools and model.
  - "Maximum 50 concurrent background agents"; background agents cannot spawn other background agents.
  - Worktree isolation exists, with branch `agent/<agentId>`.
  - Source: https://docs.snowflake.com/en/user-guide/cortex-code/extensibility

Survives session end? Definitions do. In-flight subagents do not. Worktrees with changes persist until the `cleanupPeriodDays` sweep. (worktrees.md)

## (e) Workflow tool

Extension points
- JavaScript scripts with `agent()`, `pipeline()`, `parallel()`, `phase()`, `log()` and `args`. Saved to `.claude/workflows/` or `~/.claude/workflows/`; plugins can ship `workflows/`. Source: https://code.claude.com/docs/en/workflows.md

Limits
- "No module loading", "No direct filesystem or shell access from the workflow itself", "No mid-run user input". `Date.now()` and `Math.random()` throw. (workflows.md)
- 16 concurrent agents by default (configurable 1 to 256). 4,096 items per parallel or pipeline call. "1,000 agent() calls per run." (workflows.md)
- "If you background your session or exit Claude Code while a workflow run is in progress, the run doesn't continue on its own." Resume works only within the same session. (workflows.md)
- The usage-limit pause works only in interactive subscription sessions, not under `-p` or the SDK. (workflows.md)
- The `ultracode` keyword does not trigger from `-p`, a scheduled prompt or relayed text. (workflows.md)

Known issues
- Before v2.1.305, resume could rerun completed agents. (workflows.md) No GitHub issues were searched.

Portability
- Cortex: no. Nothing equivalent on the extensibility or plugins pages.

Survives session end? No.

## (f) Auto-memory

Extension points
- Plain markdown under `~/.claude/projects/<project>/memory/`, keyed by git repo, so worktrees share it. `autoMemoryDirectory` relocates it. Source: https://code.claude.com/docs/en/memory.md
- Hooks and external tools can read and write the files. (memory.md)
- AGENTS.md is read natively from v2.1.277; by default only when no CLAUDE.md exists. (memory.md)

Limits
- "first 200 lines or 25KB of MEMORY.md, whichever comes first, load at session start." (memory.md)
- "Auto memory is machine-local … Files are not shared across machines or cloud environments." (memory.md)
- "The main conversation's auto memory isn't loaded into subagents; the exception is a fork." (memory.md)
- Auto memory can't be turned on in "A background session" or in "A session that another Claude Code session started". (memory.md)
- `--bare` skips it, and self-hosted environments default it off. (memory.md)
- InstructionsLoaded hooks don't fire for AGENTS.md. (memory.md)

Known issues
- None searched.

Portability
- Cortex: no; it has its own system.
  - `cortex memory` (remember, recall, list and other subcommands) is "Preview" and opt-in via `CORTEX_ENABLE_MEMORY`.
  - Store: `~/.snowflake/cortex/memory/`.
  - Sources: https://docs.snowflake.com/en/user-guide/cortex-code/settings and https://docs.snowflake.com/en/user-guide/cortex-code/cli-reference (snippet).
  - CoCo 1.2.58: "`cortex memory remember` now requires `--type` (or `--rule`)." (CoCo changelog)
- Instruction files: the CoCo Desktop docs list AGENTS.md, CLAUDE.md and CORTEX.md. Source: https://docs.snowflake.com/en/user-guide/cortex-code/cortex-code-desktop/instruction-files (snippet). The CLI page was not read.

Survives session end? Yes, on the same machine.

## (g) Scheduling

Extension points
- `/loop` and CronCreate (session cron), ScheduleWakeup (self-paced loop), Monitor (watches a command or socket), Desktop scheduled tasks, and cloud scheduled tasks via `/schedule` and RemoteTrigger. Sources:
  - https://code.claude.com/docs/en/scheduled-tasks.md
  - https://code.claude.com/docs/en/tools-reference.md
  - https://code.claude.com/docs/en/routines.md
  - https://code.claude.com/docs/en/desktop-scheduled-tasks.md
- Cloud tasks expose a `/fire` API endpoint. (routines.md)

| Option  | Machine on | Session | Local files | Min  |
|---------|------------|---------|-------------|------|
| Cloud   | no         | no      | fresh clone | 1 h  |
| Desktop | yes        | no      | yes         | 1 m  |
| /loop   | yes        | yes     | yes         | 1 m  |

Source for the table: scheduled-tasks.md.

Limits
- /loop (source: scheduled-tasks.md):
  - "Tasks are session-scoped."
  - 50 per session.
  - Fires only between turns, with no catch-up.
  - Recurring tasks expire after 30 days (7 days before v2.1.330).
  - Up to 30 minutes of jitter.
  - Restored on `--resume`, but background Bash and monitors are not restarted.
- Monitor: "deadline: 5 minutes by default, at most 30 minutes, and at most 10 minutes in a non-interactive run." (tools-reference.md)
- Desktop tasks (source: desktop-scheduled-tasks.md):
  - "only fires while the app is open and your computer is awake."
  - "If your computer sleeps through a scheduled time, the run is skipped". One catch-up run.
  - No documented CLI way to create one.
- Cloud tasks (source: routines.md):
  - "research preview … behavior, limits, and API surface may change."
  - Repos are cloned fresh per run.
  - Tasks belong to the individual account; 100 scheduled runs per hour per account.
  - The `/fire` beta header: "Breaking changes ship behind new dated beta header versions".
- RemoteTrigger is not available on Bedrock, Vertex or Foundry. (tools-reference.md)

Known issues
- `changelog 2.1.323`: cloud scheduled tasks no longer let a user `PostToolUse` hook replace the `ExitPlanMode` plan.
- No GitHub issues were searched.

Portability
- Cortex: no.
  - CoCo automations "run on a schedule in a Snowflake-managed sandbox".
  - "The automation sandbox can't access your local filesystem". "The supported minimum scheduling frequency is once per hour."
  - Pre-run and post-run hooks "run only for the automation's top-level run."
  - Source: https://docs.snowflake.com/en/user-guide/cortex-code/cortex-code-automations
  - CoCo 1.2.24 mentions in-session scheduled prompts. (CoCo changelog)

Survives session end? /loop: no. Desktop: yes, while the app is open and the machine is awake. Cloud: yes.

## (h) Cross-session messaging, ListAgents, Remote Control

Extension points
- SendMessage between sessions on the same machine goes over a per-session Unix socket, "never through Anthropic servers". Cross-machine delivery goes via Remote Control. Source: https://code.claude.com/docs/en/cross-session-messaging.md
- `crossSessionInbound` is accept/hold/refuse. `-p` sessions bind an inbox; `--bare` sessions do not. Scripts can post into their own session through the socket. (cross-session-messaging.md)
- Remote Control drives a local session from claude.ai or mobile. Source: https://code.claude.com/docs/en/remote-control.md

Limits
- "A session inside a container and a session on the host can't reach each other." The same holds between WSL2 and native Windows. (cross-session-messaging.md)
- Held messages drop after `dialogExpiry` (default 5 minutes). Caps: 100 held and 50 queued messages, about 1M characters, plus rate limits and dedupe. (cross-session-messaging.md)
- Messages are plain text only and "never counts as your consent". Each delivery is a full-context turn, so it costs usage. (cross-session-messaging.md)
- Cross-machine delivery requires claude.ai sign-in, not an API key or Bedrock. (cross-session-messaging.md)
- Remote Control: "API keys are not supported"; "your computer has to stay on and the claude process has to keep running". Server mode gives up after about 10 minutes offline. (remote-control.md)

Known issues
- `changelog 2.1.300`: removed `claude remote-control --sandbox/--no-sandbox`; "passing either now exits with an error".
- No GitHub issues were searched.

Portability
- Cortex: no. CoCo 1.2.46 notifies "the session that started it" when a background agent finishes. That is within one session, not across sessions. (CoCo changelog)

Survives session end? No. Delivery needs a live process; an offline cross-machine target receives on reconnect.

## (i) /usage and /cost programmatic exposure

Extension points
- Statusline JSON includes `cost.total_cost_usd`, `context_window.used_percentage`, and `rate_limits.five_hour` and `rate_limits.seven_day` (`used_percentage`, `resets_at`). Source: https://code.claude.com/docs/en/statusline.md
- OpenTelemetry exports `claude_code.cost.usage` and `token.usage` with agent, skill and plugin attributes. "OpenTelemetry export works on every setup." Sources: https://code.claude.com/docs/en/monitoring-usage.md and https://code.claude.com/docs/en/costs.md
- `claude -p --output-format json` returns `total_cost_usd`. Source: https://code.claude.com/docs/en/headless.md

Limits
- The /usage figures "are approximate and computed from local session history on this machine, so usage from other devices or claude.ai is not included." No export of the /usage breakdown is documented. (costs.md)
- `rate_limits` "appears only for claude.ai Pro, Max, and Ultra subscribers … only after the first API response." (statusline.md)
- Dollar figures are client-side list-price estimates. (costs.md, headless.md)
- The Analytics APIs are Enterprise-only or need a Console Admin key; individual Pro and Max plans have none. Source: https://code.claude.com/docs/en/analytics.md

Known issues (all snippet)
- https://github.com/anthropics/claude-code/issues/52326: an epoch value when the window is empty.
- https://github.com/anthropics/claude-code/issues/75408: the value is per-session and stale, so it drifts across terminals.
- https://github.com/anthropics/claude-code/issues/68772: shows another account's limits.
- https://github.com/anthropics/claude-code/issues/87207: per-model weekly windows are not exposed (open feature request).
- https://github.com/anthropics/claude-code/issues/45133: fields missing.
- `changelog 2.1.312`: the 5-hour window is renamed "5-hour limit" in messages.

Portability
- Cortex: no documented equivalent. CoCo bills token credits to the connection's account. (CoCo settings page)

Survives session end? Partial. Local history persists; statusline values are per session and reset on /clear.

## (j) /code-review, levels, ultra

Extension points
- `/code-review` works on any plan, with effort levels low to max plus ultra. Flags: `--fix`, `--comment`, `--post` and `--max-findings`. In `-p` it returns findings as text or JSON. A skill named `code-review` can replace it. Source: https://code.claude.com/docs/en/code-review-local.md
- `claude ultrareview [PR|base]` blocks and prints. Flags: `--json`, `--timeout` (default 45) and `--post`. Source: https://code.claude.com/docs/en/ultrareview.md
- Managed Code Review (Team and Enterprise) posts a "Claude Code Review" check run. Source: https://code.claude.com/docs/en/code-review.md

Limits
- Ultrareview (source: ultrareview.md):
  - "research preview"; needs claude.ai auth.
  - 3 free runs, then "typically $5 to $25 in usage credits".
  - Capped at 500 files and 8,000 lines.
  - Exit 0 "with or without findings". "claude -p '/code-review ultra' doesn't get you the findings."
  - The posted comment "isn't a review or an approval."
- Managed review: "By itself, a review doesn't approve or block the pull request". It can gate only through a Claude Approvals policy. (code-review.md)
- `/code-review` follows CLAUDE.md, not REVIEW.md. (code-review-local.md)

Known issues
- `changelog 2.1.147`: "Renamed `/simplify` to `/code-review`".
- `changelog 2.1.154`: "`/simplify` now runs a cleanup-only review".

Portability
- Cortex: no documented equivalent.

Survives session end? Local review: no. Ultrareview and managed review run in the cloud.

## (k) Headless, stream-json, Agent SDK

Extension points
- `-p` loads hooks, skills, plugins and memory. The stream-json `system/init` message reports plugins and plugin_errors, and subagent messages carry `parent_tool_use_id`. Source: https://code.claude.com/docs/en/headless.md
- The Agent SDK (Python and TypeScript) is "A library that runs the Claude Code binary". Source: https://code.claude.com/docs/en/agent-sdk/overview.md

Limits
- `--bare` skips hooks, skills, subagents, memory and CLAUDE.md, and "doesn't use your subscription login". It "will become the default for -p in a future release." (headless.md)
- `-p` starts in Manual permission mode from v2.1.302. Background work is capped at 10 minutes at exit. Plugin monitors don't start. (headless.md, components.md)
- "Unless previously approved, Anthropic does not allow third party developers to offer claude.ai login or rate limits for their products, including agents built on the Claude Agent SDK." (agent-sdk/overview.md)
- `-p` "runs project hooks even in untrusted folders". (headless.md)

Known issues
- The docs index lists "TypeScript SDK V2 session API (removed)". Source: https://code.claude.com/llms.txt

Portability
- Cortex: no; flags differ. It has its own Agent SDK: https://docs.snowflake.com/en/en/user-guide/cortex-code-agent-sdk/cortex-code-agent-sdk (not fetched).

Survives session end? n/a.

## Contradicting evidence and churn

- **The premise that Cortex cannot load Claude Code plugins is now partly false.**
  - CoCo reads `.claude-plugin/plugin.json`, `.claude/skills`, `.claude/agents` and `.claude/settings.json` hooks.
  - The contracts are narrower: 11 hook events, 2 of them blocking, 4 agent frontmatter keys, and no documented `bin/` or `${CLAUDE_PLUGIN_ROOT}`.
  - Sources: the cortex-code-plugins and extensibility pages above.
- Renames:
  - routines became "cloud scheduled tasks" (routines.md);
  - `/simplify` became `/code-review` (`changelog 2.1.147`), then `/simplify` came back as cleanup-only (`changelog 2.1.154`).
- Removals:
  - the TaskOutput tool (`changelog 2.1.277`);
  - the `subagentStatusLine` setting (`changelog 2.1.323`);
  - the `/agents` wizard (`changelog 2.1.281`);
  - the "Default teammate model" setting (`changelog 2.1.234`);
  - the remote-control `--sandbox` flags (`changelog 2.1.300`);
  - the TypeScript SDK V2 session API (llms.txt).
- Default changes:
  - fork mode on (v2.1.232 interactive, v2.1.302 everywhere);
  - `-p` starts in Manual mode (v2.1.302);
  - cron expiry raised from 7 to 30 days (v2.1.330);
  - `--bare` announced as the future `-p` default.
- Still labelled preview or experimental: cloud scheduled tasks, ultrareview, agent hooks, the manifest `experimental` container, and the dated `/fire` beta header.
- Stale closures: the worktree-isolation bugs #83454 and #48927 were closed by the stale bot, not fixed. A closed state there means neither "fixed" nor "won't fix".
