# T1: Claude Code CLI feature inventory (as of 2026-12-03)

Scope: everything used from inside a `claude` CLI session or its config. Hosted and cloud products are T2 and appear only in the cross-reference list at the end.

Sources: the Claude Code changelog (cited as `changelog 2.1.NNN`, the version whose section holds the entry; a local cache whose newest section is 2.1.332) and the official docs at https://code.claude.com/docs (page map: https://code.claude.com/docs/llms.txt). Release dates come from GitHub release tags: v2.1.154 was 2026-05-28, v2.1.196 2026-06-29, v2.1.200 2026-07-03, v2.1.250 2026-08-28 and v2.1.300 2026-10-14, so "since 2026-07-01" means roughly 2.1.197 and later. npm showed 2.1.335 as `latest` and 2.1.332 as `stable` on 2026-12-03.

"Since" gives the changelog entry that introduced the feature. Where the changelog has no clear introduction entry, it says "by 2.1.NNN" (the earliest entry that mentions it) or "not found in changelog". Status is GA unless the docs or changelog label the feature otherwise.

## Inventory

### Core tools and execution

- T1-01 **Core file, shell and web tools**: Read, Write, Edit, Glob, Grep, Bash, PowerShell (Windows), NotebookEdit, WebFetch and WebSearch, all governed by permission rules. Glob and Grep are absent by default on macOS, Linux and WSL. Status: GA (PowerShell opt-in preview). Since: pre-1.0; PowerShell changelog 2.1.84. Source: https://code.claude.com/docs/en/tools-reference, changelog 2.1.84.
- T1-02 **LSP code intelligence**: an `LSP` tool for go-to-definition, references and type diagnostics through language servers, also shipped as code-intelligence plugins. Status: GA. Since: changelog 2.0.74. Source: https://code.claude.com/docs/en/tools-reference, https://code.claude.com/docs/en/plugins/code-intelligence.
- T1-03 **Background tasks and task control**: Ctrl+B backgrounds running bash commands and agents, `/tasks` (alias `/bashes`) manages them, and TaskStop stops one by ID or name. Output is read from a file with Read. Status: GA. Since: changelog 2.1.0 (unified Ctrl+B); TaskOutput removed in 2.1.277. Source: https://code.claude.com/docs/en/interactive-mode, https://code.claude.com/docs/en/tools-reference.
- T1-04 **Task list tools**: TaskCreate, TaskGet, TaskList and TaskUpdate track a session checklist with dependencies. They replace TodoWrite, which `CLAUDE_CODE_ENABLE_TASKS=0` brings back. The `TaskCreated` and `TaskCompleted` hooks fire on them. Status: GA. Since: by changelog 2.1.84 (TaskCreated hook). Source: https://code.claude.com/docs/en/tools-reference.
- T1-05 **Monitor tool**: runs a background command or WebSocket and feeds each output line back as an event. Plugins can ship monitors. Status: GA. Since: changelog 2.1.98. Source: https://code.claude.com/docs/en/tools-reference, changelog 2.1.98.
- T1-06 **Code Mode (REPL tool)**: Claude writes JavaScript that makes many tool calls in one step. It is opt-in through `CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1`, terminal only, and needs 5.5-generation models. Status: experimental. Since: changelog 2.1.323. Source: https://code.claude.com/docs/en/code-mode.
- T1-07 **Tool search and deferred tools**: when MCP tool descriptions grow past a threshold, those tools are deferred and loaded on demand with ToolSearch. WaitForMcpServers waits for slow servers. Status: GA. Since: changelog 2.1.7 (on by default). Source: https://code.claude.com/docs/en/mcp, https://code.claude.com/docs/en/tools-reference.

### Commands, skills and extensions

- T1-08 **Slash commands and the command menu**: built-in `/` commands, queued while a turn runs (some run at once). Up to six skills can be stacked in one message. Status: GA. Since: pre-1.0. Source: https://code.claude.com/docs/en/commands.
- T1-09 **Skills**: SKILL.md instruction packages invoked with `/name` or by Claude. They support frontmatter for `context: fork`, effort, tools and hooks, hot reload, `/skills` and `/reload-skills`, and MCP-server skills (beta, 2.1.332). Status: GA. Since: changelog 2.0.20; merged with slash commands in 2.1.3. Source: https://code.claude.com/docs/en/skills, changelog 2.1.332.
- T1-10 **Bundled skills**: shipped skills that include /code-review, /simplify, /batch, /loop, /run, /verify, /run-skill-generator, /fewer-permission-prompts, /update-config, /keybindings, /claude-api, /dataviz, /workflow-authoring, /plugin-authoring, /design and /deep-research (a workflow). Status: GA. Since: changelog 2.1.63 (first bundled: /simplify, /batch). Source: https://code.claude.com/docs/en/commands, https://code.claude.com/docs/en/skills.
- T1-11 **/skill-doctor**: shows each skill's context cost and how often it is used, to find skills to turn off. It needs feature-flag fetching. Status: GA. Since: changelog 2.1.261 (the docs say v2.1.252). Source: https://code.claude.com/docs/en/commands, changelog 2.1.261.
- T1-12 **Plugins and marketplaces**: install and package skills, agents, hooks, MCP servers, workflows, themes and monitors through `/plugin`, `claude plugin ...`, marketplaces, dependencies, `claude plugin validate` and `/reload-plugins`. Status: GA. Since: changelog 2.0.12. Source: https://code.claude.com/docs/en/plugins/overview, https://code.claude.com/docs/en/plugins/cli-reference.
- T1-13 **Plugin evals (`claude plugin eval`)**: runs a plugin's eval suite against Claude Code and gives scored, reproducible results as a JSON and HTML report. Status: GA. Since: changelog 2.1.269. Source: https://code.claude.com/docs/en/plugin-evals, changelog 2.1.269.
- T1-14 **Mods**: JavaScript or TypeScript handlers in a plugin that run inside Claude Code. They can draw panes and bands, restyle the spinner and rows, guard tool calls, add commands, and send notifications. Built-in mods include diff, You should know and easel. Status: GA (no label in the docs). Since: changelog 2.1.287 (docs: mods need v2.1.287 in the terminal). Source: https://code.claude.com/docs/en/plugins/mods/overview, changelog 2.1.287, 2.1.330.
- T1-15 **Anthropic marketplace utility plugins**: the official marketplace ships `claude-code-setup` (the claude-automation-recommender skill) and `session-report`. These are installable plugins, not bundled skills. Status: GA. Since: not found in changelog. Source: https://code.claude.com/docs/en/plugins/anthropic-marketplaces.
- T1-16 **MCP client**: connects stdio, SSE and HTTP servers with `claude mcp`, `.mcp.json` scopes, OAuth, `/mcp`, @-mentioned resources, prompts as commands, `list_changed` and elicitation. claude.ai connectors also load. Status: GA. Since: pre-1.0 (project scope changelog 0.2.50). Source: https://code.claude.com/docs/en/mcp.
- T1-17 **Channels**: `--channels` lets MCP servers push events, such as CI results or chat, into a running session. It can relay permission prompts. Status: research preview. Since: changelog 2.1.80; permission relay 2.1.81. Source: https://code.claude.com/docs/en/channels, changelog 2.1.80.
- T1-18 **Hooks**: settings-file handlers of five types (command, http, mcp_tool, prompt, and agent, which is experimental). They cover 34 events, listed below. Status: GA. Since: changelog 1.0.38; newest event 2.1.332. Source: https://code.claude.com/docs/en/hooks.
  - SessionStart, Setup, UserPromptSubmit, UserPromptExpansion, PreSkillShellCommand, PreToolUse, PermissionRequest, PermissionDenied, PostToolUse, PostToolUseFailure, PostToolBatch, Notification, MessageDisplay
  - SubagentStart, SubagentStop, TaskCreated, TaskCompleted, Stop, StopFailure, TeammateIdle, InstructionsLoaded, ConfigChange, CwdChanged, DirectoryAdded, FileChanged
  - WorktreeCreate, WorktreeRemove, PreCompact, PostCompact, PreModelSwitch, PostModelSwitch, Elicitation, ElicitationResult, SessionEnd

### Agents and orchestration

- T1-19 **Custom subagents**: agent definitions in `.claude/agents/`. The `/agents` wizard was removed in 2.1.198; Explore is built in.
  - Frontmatter keys: name, description, tools, disallowedTools, model, permissionMode, maxTurns, autoCompactWindow, skills, mcpServers, hooks, memory, background, omitClaudeMd, effort, isolation, color, initialPrompt, experimental.
  - Status: GA. Since: changelog 1.0.60. Source: https://code.claude.com/docs/en/sub-agents, changelog 2.1.198.
- T1-20 **Agent tool spawn options**: per-call `model`, `effort` (2.1.292) and `background`, plus `isolation: worktree` (2.1.49). Subagents start in the background by default. `isolation: remote` was seen in this build's tool schema but is not documented. Status: GA. Since: changelog 2.0.60 (background agents). Source: https://code.claude.com/docs/en/sub-agents, changelog 2.1.49, 2.1.292.
- T1-21 **Forked subagents**: `subagent_type: "fork"` or `/subtask` starts a background subagent that inherits the full conversation. It is on by default, including in `-p` (2.1.302), and controlled by `CLAUDE_CODE_FORK_SUBAGENT`. Status: GA. Since: by changelog 2.1.121. Source: https://code.claude.com/docs/en/sub-agents, changelog 2.1.302.
- T1-22 **SubagentHandback**: in auto mode, a local subagent returns its final report through a tool call that the classifier reviews. Status: GA. Since: changelog 2.1.271. Source: https://code.claude.com/docs/en/tools-reference, changelog 2.1.271.
- T1-23 **Agent teams**: a lead session supervises peer teammate sessions through a shared task list and messages, shown in-process or in split panes. It is enabled with `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`. Status: research preview (experimental). Since: changelog 2.1.32. Source: https://code.claude.com/docs/en/agent-teams, changelog 2.1.32.
- T1-24 **Dynamic workflows**: the Workflow tool runs a JavaScript script that orchestrates up to hundreds of subagents.
  - Also covers: `/workflows` (watch, pause, resume, save), `/deep-research`, the `ultracode` keyword and effort, saved and plugin workflows, and size guidelines.
  - Status: GA on paid plans (Pro opts in through `/config`). Since: changelog 2.1.154. Source: https://code.claude.com/docs/en/workflows, changelog 2.1.154.
- T1-25 **Cross-session messaging**: SendMessage and ListAgents (also `/list-agents`, `/peers`) let one session message another on this machine, on other machines through Remote Control, or in the cloud. Includes `notify_when_idle` and `crossSessionInbound`. Status: GA. Since: changelog 2.1.224. Source: https://code.claude.com/docs/en/cross-session-messaging, changelog 2.1.224.
- T1-26 **Agent view and background sessions**: `claude agents` lists every session. `--bg`, `/background`, `/fork` (a background copy) and `claude attach` move sessions to and from the background. Status: research preview. Since: changelog 2.1.139; `/fork` as a background copy 2.1.212. Source: https://code.claude.com/docs/en/agent-view, changelog 2.1.139.
- T1-27 **/batch**: a bundled skill that splits a large change into 5 to 30 independent units and runs them as parallel worktree agents after you approve the plan. Status: GA. Since: changelog 2.1.63. Source: https://code.claude.com/docs/en/commands, changelog 2.1.63.

### Sessions, context and memory

- T1-28 **Sessions**: `--continue`/`--resume`, `--name`/`/rename`, `/branch` (conversation branch), `/btw` side questions, `/recap`, `/export` and `/copy`. Status: GA. Since: pre-1.0; `/branch` 2.1.77; `/btw` by 2.1.163; recap 2.1.108. Source: https://code.claude.com/docs/en/sessions, https://code.claude.com/docs/en/commands.
- T1-29 **Checkpoints and rewind**: `/rewind` (aliases `/checkpoint`, `/undo`) or Esc Esc rewinds the conversation, code, or both to an earlier point, or summarizes from a chosen message. Status: GA. Since: changelog 2.0.0. Source: https://code.claude.com/docs/en/checkpointing.
- T1-30 **Context and compaction**: `/context` shows the token breakdown. `/compact`, auto-compact, `/autocompact` and `/clear` manage context; idle compaction exists; PreCompact and PostCompact hooks fire around it. Status: GA. Since: `/context` changelog 1.0.86. Source: https://code.claude.com/docs/en/context-window, https://code.claude.com/docs/en/commands.
- T1-31 **Instruction memory**: CLAUDE.md files at all scopes, `.claude/rules/`, AGENTS.md (built-in mod), `/memory`, `/init` and `--add-dir` loading. Status: GA. Since: pre-1.0. Source: https://code.claude.com/docs/en/memory.
- T1-32 **Auto memory**: Claude saves useful context to a per-project memory directory indexed by MEMORY.md, shared across worktrees and managed with `/memory`. Subagents take `memory` scopes. Status: GA. Since: changelog 2.1.59; subagent `memory` 2.1.33. Source: https://code.claude.com/docs/en/memory, changelog 2.1.59.

### Permissions, safety and modes

- T1-33 **Permission rules**: allow, ask and deny rules per tool and specifier, `/permissions` (with Recent and Auto mode tabs), working directories, and per-subcommand Bash matching. Status: GA. Since: pre-1.0. Source: https://code.claude.com/docs/en/permissions.
- T1-34 **Permission modes and plan mode**: default, acceptEdits, plan, auto, dontAsk and bypassPermissions, cycled with Shift+Tab. Plan mode uses EnterPlanMode/ExitPlanMode and `/plan`; `opusplan` is a model setting. Status: GA. Since: plan mode by changelog 1.0.33; `/plan` 2.1.0. Source: https://code.claude.com/docs/en/permission-modes.
- T1-35 **Auto mode**: a classifier approves or blocks each action instead of prompting. Configured with `autoMode` allow, soft_deny, hard_deny and environment, plus `/auto-mode-setup`. Status: GA on all plans (no label in the docs). Since: by changelog 2.1.86; opt-in flag dropped 2.1.111; consent dropped 2.1.152. Source: https://code.claude.com/docs/en/permission-modes, https://code.claude.com/docs/en/auto-mode-config.
- T1-36 **Sandboxed Bash**: OS-level filesystem and network isolation for Bash, set with `/sandbox` and `sandbox.*` settings, including credential masking and strict mode. Status: GA. Since: changelog 2.0.24. Source: https://code.claude.com/docs/en/sandboxing.
- T1-37 **Worktrees**: `--worktree`/`-w` starts a session in an isolated git worktree. The EnterWorktree and ExitWorktree tools switch a running session into and out of one. WorktreeCreate and WorktreeRemove hooks support other VCSs. Status: GA. Since: changelog 2.1.49 (`--worktree`); ExitWorktree 2.1.72. Source: https://code.claude.com/docs/en/worktrees.
- T1-38 **Safe mode and bare mode**: `--safe-mode` starts with all customizations off. `--bare` skips hooks, LSP, plugins and skill walks for fast scripted runs. Status: GA. Since: changelog 2.1.169 (`--safe-mode`), 2.1.81 (`--bare`). Source: https://code.claude.com/docs/en/cli-reference.

### Model, effort and spend

- T1-39 **Model selection**: `/model`, `--model`, aliases, `availableModels` allowlists, `--fallback-model` and `/config` model. Status: GA. Since: pre-1.0. Source: https://code.claude.com/docs/en/model-config.
- T1-40 **Effort levels and ultracode**: `/effort` and `--effort` set low through max. The ultracode toggle plans a workflow for every task. Skills and agents can set `effort`. Status: GA. Since: changelog 2.1.76 (`/effort`). Source: https://code.claude.com/docs/en/model-config, https://code.claude.com/docs/en/workflows.
- T1-41 **Fast mode**: `/fast` runs supported Opus models at higher speed. Fast mode on Opus 4.8 was deprecated on 2026-10-30, with removal set for 2026-11-30. Status: GA (the research-preview label came off on Opus 5.5 in 2.1.304). Since: changelog 2.1.36. Source: https://code.claude.com/docs/en/fast-mode, changelog 2.1.316.
- T1-42 **Advisor tool**: `/advisor`, `advisorModel` or `--advisor` pairs the main model with a stronger server-side advisor that Claude consults at decision points. Status: experimental. Since: by changelog 2.1.117. Source: https://code.claude.com/docs/en/advisor.
- T1-43 **Usage and cost panel**: `/usage` (aliases `/cost`, `/stats`) shows session cost, plan limits, a "What's contributing" breakdown, a Loops breakdown and warnings that can be fixed in one step. Status: GA. Since: changelog 2.0.0; Loops 2.1.243; warnings 2.1.299. Source: https://code.claude.com/docs/en/costs, https://code.claude.com/docs/en/commands.
- T1-44 **Usage reports and onboarding**: `/insights` writes an HTML report on usage patterns, `/team-onboarding` builds a ramp-up guide (with ShareOnboardingGuide), and `/powerup` gives interactive feature lessons. Status: GA. Since: changelog 2.1.101 (`/team-onboarding`), 2.1.90 (`/powerup`). Source: https://code.claude.com/docs/en/commands, https://code.claude.com/docs/en/costs.

### Scheduling and long-running work

- T1-45 **/loop and ScheduleWakeup**: runs a prompt on a fixed interval or a self-paced one. Claude picks a 1 to 60 minute delay with ScheduleWakeup. A bare `/loop` runs the maintenance prompt or `loop.md`. Status: GA. Since: changelog 2.1.71. Source: https://code.claude.com/docs/en/scheduled-tasks.
- T1-46 **Session cron tools**: CronCreate, CronList and CronDelete hold up to 50 cron tasks per session, recurring or one-shot. Recurring tasks expire after 30 days (7 before 2.1.330), and tasks are restored on resume. Status: GA. Since: changelog 2.1.71. Source: https://code.claude.com/docs/en/scheduled-tasks.
- T1-47 **/goal**: sets a completion condition, and Claude keeps working across turns until the condition is met. It works interactively, with `-p` and over Remote Control. Status: GA. Since: changelog 2.1.139. Source: https://code.claude.com/docs/en/goal, changelog 2.1.139.

### Interaction and notifications

- T1-48 **AskUserQuestion with previews**: multiple-choice questions with optional per-option previews, notes and an external editor for "Other". Status: GA. Since: by changelog 2.1.70 (previews). Source: https://code.claude.com/docs/en/tools-reference.
- T1-49 **PushNotification**: Claude sends a desktop notification, or a phone push through Remote Control or a cloud session. Status: GA. Since: changelog 2.1.110. Source: https://code.claude.com/docs/en/tools-reference, changelog 2.1.110.
- T1-50 **Feedback and session-ending tools**: SendFeedback drafts a bug or behavior report for you to review in `/feedback`. EndConversation ends a session on confirmed request or sustained abuse. Status: GA. Since: changelog 2.1.247 (SendFeedback; the docs say v2.1.238). Source: https://code.claude.com/docs/en/tools-reference.

### Review and quality

- T1-51 **/code-review (local)**: reviews a diff, PR, branch or path at low through max effort, with `--fix`, `--comment`, `--max-findings` and `ultra` (cloud). It runs as a background subagent and reports through ReportFindings. Alias `/review`. Status: GA. Since: changelog 2.1.147; background subagent 2.1.218. Source: https://code.claude.com/docs/en/code-review-local.
- T1-52 **/simplify**: a cleanup-only review (reuse, simplification, efficiency) that applies its fixes. Status: GA. Since: changelog 2.1.63; renamed to `/code-review` in 2.1.147; returned as cleanup-only in 2.1.154. Source: https://code.claude.com/docs/en/commands, changelog 2.1.154.
- T1-53 **/security-review**: reviews the branch diff against origin's default branch for vulnerabilities such as injection, auth and data exposure. Status: GA. Since: not found in changelog. Source: https://code.claude.com/docs/en/commands.
- T1-54 **/run, /verify and /run-skill-generator**: bundled skills that build, launch and drive your app to confirm a change works. The generator writes a per-project run skill. Status: GA. Since: not found in changelog. Source: https://code.claude.com/docs/en/skills.

### Configuration and interface

- T1-55 **Settings system**: `settings.json` at user, project, local and managed scopes, plus `/config`, `/update-config`, `--settings` and env vars. Status: GA. Since: pre-1.0. Source: https://code.claude.com/docs/en/settings, https://code.claude.com/docs/en/settings-reference.
- T1-56 **Status line**: a custom script-driven status line set with `/statusline`. It receives JSON with workspace, cost and rate-limit fields. Status: GA. Since: changelog 1.0.71. Source: https://code.claude.com/docs/en/statusline.
- T1-57 **Keybindings**: `keybindings.json` with per-context bindings and chords, edited through `/keybindings`. Status: GA. Since: changelog 2.1.18. Source: https://code.claude.com/docs/en/keybindings.
- T1-58 **Themes**: `/theme`, named custom themes in `~/.claude/themes/`, and themes shipped by plugins (manifest `experimental.themes`). Status: GA. Since: changelog 2.1.118. Source: https://code.claude.com/docs/en/terminal-config, changelog 2.1.118.
- T1-59 **Output styles**: system-prompt personas (Explanatory, Learning, or custom), fixed at session start since 2.1.73. Status: GA. Since: changelog 1.0.81. Source: https://code.claude.com/docs/en/output-styles.
- T1-60 **Terminal UI modes**: the fullscreen renderer (`/tui`), `/focus` view, vim editor mode, `/color`, accessibility and screen-reader support. Status: GA. Since: changelog 2.1.110 (`/tui`). Source: https://code.claude.com/docs/en/fullscreen, https://code.claude.com/docs/en/accessibility.
- T1-61 **Voice dictation**: `/voice` speech-to-text in 20 languages, with tap or push-to-talk and a rebindable key. Status: GA. Since: by changelog 2.1.69. Source: https://code.claude.com/docs/en/voice-dictation.

### Headless and integrations

- T1-62 **Headless and print mode**: `-p` with `--output-format text|json|stream-json`, `--input-format stream-json`, `--permission-prompt-tool`, `--max-budget-usd`, `--json-schema`, and `--include-partial-messages` for scripts and CI. Status: GA. Since: pre-1.0 (SDK 1.0.23). Source: https://code.claude.com/docs/en/headless, https://code.claude.com/docs/en/cli-reference.
- T1-63 **IDE integrations**: a native VS Code extension, a JetBrains plugin and `/ide`. They share diffs, selections and diagnostics with the CLI session. Status: GA. Since: changelog 2.0.0 (native VS Code). Source: https://code.claude.com/docs/en/vs-code, https://code.claude.com/docs/en/jetbrains.
- T1-64 **Deep links**: `claude-cli://open?q=...` URLs launch a local session with a prompt. Status: GA. Since: by changelog 2.1.91. Source: https://code.claude.com/docs/en/deep-links.

## Removed or unshipped (CLI side)

- TaskOutput tool: deprecated in changelog 2.1.83, removed in 2.1.277. Read the task's output file instead.
- `/ultraplan` (cloud planning): removed in changelog 2.1.222. Use plan mode.
- `/agents` interactive wizard: removed in changelog 2.1.198. Ask Claude, or edit `.claude/agents/`.
- `/simplify` was renamed to `/code-review` in 2.1.147, then reintroduced as a separate cleanup-only skill in 2.1.154.
- `subagentStatusLine` setting: removed in changelog 2.1.323.
- Fast mode on Opus 4.7: removed in changelog 2.1.219. Fast mode on Opus 4.8 was deprecated in 2.1.316, with removal set for 2026-11-30.
- `/output-style` command: deprecated in changelog 2.1.73 in favor of `/config`. The docs still list it.
- `/tag` and `/vim` commands: removed in changelog 2.1.92. The docs commands page still lists `/vim`; vim mode moved to `/config` as the editor mode.
- `# quick memory` shortcut: removed in changelog 2.0.70.
- AgentOutputTool and BashOutputTool: unshipped in changelog 2.0.64 for TaskOutput, which was itself later removed.
- `claude config` command: unshipped in changelog 2.0.0.

## Cross-references to T2 (CLI entry points only)

- `/ship` and `/steward` bundled skills: Claude Ship and PR Steward (https://code.claude.com/docs/en/ship-command).
- `/code-review ultra`, `/ultrareview` and `claude ultrareview`: the cloud review backend (changelog 2.1.111, 2.1.120).
- `/schedule` (alias `/routines`) and the RemoteTrigger tool: cloud scheduled tasks, renamed from "routines" in changelog 2.1.332.
- `/remote-control`, `claude remote-control`, `/teleport`, `/remote-env` and `/autofix-pr`: Remote Control and cloud sessions.
- The Artifact tool, `/artifacts`, `/design`, `/design-sync`, `/slides`, `/motion` and `/whiteboard`: Artifacts and Claude Design.
- `/chrome` and computer use from the CLI; `/desktop`, `/mobile` and `/install-slack-app` (Claude Tag); `/claude-api` (the Claude API and Managed Agents).
- Projects (https://code.claude.com/docs/en/claude-projects, public beta, cloud) and Claude Approvals are cloud products with no T1 row.
- The cloud-only tools ListPlugins, ListSkills, SearchPlugins, SearchSkills, SuggestPluginInstall, SuggestSkills, SendUserFile and propose_skills.

## Seed check

Every T1 scope item is covered:

- Built-in tools: T1-01 to T1-07.
- Slash commands and bundled skills: T1-08 and T1-10.
- Settings: T1-55. Permissions: T1-33. Auto mode: T1-35. Sandbox: T1-36.
- Model, effort and fast mode: T1-39 to T1-41.
- Hooks: T1-18, all 34 events.
- Plugins, marketplaces, `claude plugin eval`, skill-doctor and mods: T1-12, T1-13, T1-11 and T1-14. Mods cover themes, panels, bands, spinner and toasts (`$.ui.notify`). The statusline is T1-56.
- Skills: T1-09.
- Custom subagents with model, effort, maxTurns, disallowedTools, background, isolation and fork: T1-19 to T1-21.
- Workflow tool and `/workflows`: T1-24. SendMessage, ListAgents and agent teams: T1-25 and T1-23.
- Auto-memory: T1-32. `/usage` and `/cost`: T1-43.
- `/loop` and ScheduleWakeup: T1-45. Monitor: T1-05. CronCreate, CronList and CronDelete: T1-46. TaskStop: T1-03.
- Plan mode: T1-34. EnterWorktree and ExitWorktree: T1-37. AskUserQuestion: T1-48. ToolSearch: T1-07. PushNotification: T1-49.
- `/code-review`, `/simplify` and `/security-review`: T1-51 to T1-53.
- session-report and claude-automation-recommender: T1-15. fewer-permission-prompts: T1-10.
- Statusline, keybindings, themes and output styles: T1-56 to T1-59.
- MCP: T1-16. Headless flags: T1-62. Checkpoints: T1-29. Compaction and `/context`: T1-30. IDE: T1-63.

Corrections to the seed list:

- TaskOutput no longer exists (removed in 2.1.277).
- Fork is not a frontmatter key. It is the `fork` subagent type, `/subtask`, or `CLAUDE_CODE_FORK_SUBAGENT`.
- `isolation: remote` was seen in this build's Agent tool schema, but no docs page or changelog entry was found for it.
- session-report and claude-automation-recommender come from the Anthropic marketplace plugins, not from the bundled skills.
