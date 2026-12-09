# T2: Claude platform inventory outside the Claude Code CLI (as of 2026-12-03)

Track T2 of the claude-native-vs-bespoke study. Scope: every Claude product surface outside the in-CLI tool and command set (T1 owns those), cited to official Anthropic pages. Retrieved 2026-12-03. One row per product capability family. Rows marked "unstated" mean the page read this pass carried no status label; nothing in this file is inferred without saying so.

## Claude Ship

- **What it is:** a set of three Anthropic-hosted agents for GitHub pull requests: Code Review (finds problems), PR Steward (pushes fixes for failing checks, merge conflicts and review comments), and Claude Approvals (applies a team-written approval policy in `.claude/approvals.yml` and reports who still has to approve). Your GitHub branch rules decide what merges. A local companion, `/ship` and `/steward`, runs the same review-then-watch loop inside your own Claude Code session.
- **Who it is for:** organizations on Team and Enterprise plans with repositories on GitHub. Not available with Zero Data Retention, the HIPAA configuration, or customer-managed encryption keys. Turned on by an Owner at Organization settings > Claude Ship.
- **Launch date:** 2026-11-23 (announcement date).
- **Status:** Code Review is GA. PR Steward and Claude Approvals are public beta.
- **Billing:** billed per token through the organization's usage credits, separately from the plan's included usage. Admins can set spend limits for Code Review and PR Steward.
- **Official sources:** announcement https://claude.com/resources/articles/introducing-claude-ship (2026-11-23); docs https://code.claude.com/docs/en/claude-ship; product page https://claude.com/product/claude-ship.
- **Verbatim, docs page:** "Claude Ship is a set of agents that help get your team's GitHub pull requests ready to merge"
- **Verbatim, docs page:** "Each agent is billed on token usage through your organization's usage credits, separately from your plan's included usage."
- **Verbatim, announcement (as extracted by the fetch tool):** "That's why we built Claude Ship, available today in beta. It can review PRs, fix them, and decide what's ready to merge based on policies each team sets."
- **Verbatim, announcement (as extracted by the fetch tool):** "Claude Ship is available on Claude Team and Enterprise plans for repositories on GitHub."
- **Changelog note:** the local Claude Code changelog cache (newest entry v2.1.332) has no "Claude Ship" or "/ship" add entry. The `/ship` docs require v2.1.330 or later, so the CLI side shipped around v2.1.330 without a changelog line naming it.

## Inventory

### Pull requests and code review

- T2-01 **Claude Ship (umbrella)** — Org-level bundle of three hosted GitHub PR agents: review, fix, policy approval; merges stay governed by GitHub branch rules. Status: beta. Since: 2026-11-23. Billing: separate. Source: https://code.claude.com/docs/en/claude-ship
- T2-02 **Code Review for GitHub** — Hosted multi-agent PR review with verification, inline severity-ranked comments and a check run; Quick/Standard/Deep levels; `@claude review` comment trigger; `REVIEW.md` tuning. Status: GA. Since: before 2026-11-23 (exact date not found). Billing: separate. Source: https://code.claude.com/docs/en/code-review
- T2-03 **PR Steward** — Hosted agent that pushes fixes for failing checks, merge conflicts and review comments; never approves or merges; reads `.claude/skills/steward/SKILL.md`. Status: beta. Since: 2026-11-23. Billing: separate. Source: https://code.claude.com/docs/en/pr-steward
- T2-04 **Claude Approvals** — Policy-file check (`.claude/approvals.yml`) deciding approvers per path, with classifiers and an observe mode. Status: beta. Since: 2026-11-23. Billing: separate. Source: https://code.claude.com/docs/en/approvals
- T2-05 **/ship and /steward (local PR watch)** — Commits, pushes, opens the PR, reviews, then watches up to seven days fixing checks and comments from your session. Status: unstated. Since: v2.1.330. Billing: included. Source: https://code.claude.com/docs/en/ship-command
- T2-06 **Ultrareview** — `/code-review ultra` or `claude ultrareview`: fleet of reviewer agents in a cloud sandbox, findings independently reproduced; optional post to PR. Status: research preview. Since: before v2.1.227 (post flag). Billing: separate (3 free runs, then about $5 to $25 per run in usage credits). Source: https://code.claude.com/docs/en/ultrareview
- T2-07 **Claude Code GitHub Actions and GitLab CI/CD** — `anthropics/claude-code-action@v1` runs Claude Code in your CI on `@claude` mentions, any event, or cron; skills and plugins as prompts. Status: GA (v1). Since: unknown. Billing: separate (API key) or included (subscription OAuth token), plus CI minutes. Source: https://code.claude.com/docs/en/github-actions
- T2-08 **Claude Security** — Multi-agent vulnerability scan with verified findings and patches, as a plugin (session, shell, Actions) and a managed Enterprise service. Status: unstated. Since: unknown. Billing: included (plugin in session); managed product Enterprise, terms not read. Source: https://code.claude.com/docs/en/claude-security

### Hosted and remote execution

- T2-09 **Claude Code in the cloud (claude.ai/code, cloud sessions)** — Sessions on Anthropic-managed VMs started from browser, mobile, desktop or `claude --cloud`; pulled local with `--teleport`; keep running with laptop closed. Status: unstated (no preview label on page). Since: unknown. Billing: included (no separate VM charge). Source: https://code.claude.com/docs/en/claude-code-on-the-web
- T2-10 **Auto-fix pull requests (cloud)** — A cloud session watches a PR and fixes CI failures and review comments as they arrive; also `/autofix-pr`. Status: unstated. Since: unknown. Billing: included. Source: https://code.claude.com/docs/en/claude-code-on-the-web
- T2-11 **Cloud and self-hosted environments** — Configurable cloud environments (network levels, setup scripts) and self-hosted runners that execute cloud sessions, scheduled tasks and Claude Tag sessions inside your network. Status: beta (self-hosted, Team and Enterprise). Since: unknown. Billing: included. Source: https://code.claude.com/docs/en/self-hosted-environments
- T2-12 **Remote Control** — Drive a local Claude Code session from claude.ai/code, mobile or another computer; server mode runs up to 32 sessions, `--spawn worktree` per session; push notifications. Status: unstated. Since: before v2.1.200. Billing: included. Source: https://code.claude.com/docs/en/remote-control
- T2-13 **Projects (project coordinator)** — One coordinating conversation that splits a stream of tasks into parallel cloud threads with shared repos, instructions and project memory; Overview pane; threads can run locally. Status: beta. Since: 2026-09-17. Billing: included (draws plan faster). Source: https://code.claude.com/docs/en/claude-projects
- T2-14 **Cloud scheduled tasks (formerly routines)** — Saved prompt + repos + connectors run on Anthropic cloud by schedule, HTTP API trigger with bearer token, or GitHub events; `/schedule` from CLI. Status: research preview (Claude Code). Since: 2026-04 (week 16). Billing: included; overage on usage credits. Source: https://code.claude.com/docs/en/routines

### Client apps and computer control

- T2-15 **Desktop app (Code tab)** — Parallel sessions with worktree isolation, browser preview pane, visual diff review, SSH remote sessions, Desktop scheduled tasks; Linux beta; Dispatch being retired. Status: GA (Linux beta). Since: unknown. Billing: included. Source: https://code.claude.com/docs/en/desktop
- T2-16 **Mobile app (Code tab) and Dispatch** — Phone client for cloud sessions, Projects, Remote Control and push notifications; Dispatch messages tasks to Desktop but is retiring. Status: unstated (Dispatch: retiring, closed to new users). Since: unknown. Billing: included. Source: https://code.claude.com/docs/en/mobile
- T2-17 **IDE extensions (VS Code, JetBrains)** — Claude Code inside the editor, sharing settings such as Chrome enablement with the CLI. Status: unstated. Since: unknown. Billing: included. Source: https://code.claude.com/docs/en/vs-code
- T2-18 **Claude in Chrome** — Browser extension giving Claude Code, Cowork and chat a logged-in Chrome/Edge to test, debug, fill forms, record GIFs. Status: unstated. Since: unknown. Billing: included (direct Anthropic plans only). Source: https://code.claude.com/docs/en/chrome
- T2-19 **Computer use (apps)** — Claude controls native apps via screenshots and input; CLI macOS only, Desktop macOS and Windows; one session holds the lock. Status: research preview (Pro, Max, Ultra); beta rolling out to Team and Enterprise from 2026-11-20 per release notes. Since: 2026-03-23 (Cowork). Billing: included. Source: https://code.claude.com/docs/en/computer-use
- T2-20 **Cowork** — Agentic workspace in Claude Desktop on the Claude Code architecture: local files, sub-agents, scheduled tasks, plugins, memory; remote sessions on web and mobile. Status: GA (macOS, Windows); remote sessions beta. Since: 2026-01-12 preview, 2026-04-09 GA. Billing: included. Source: https://claude.com/docs/cowork/overview
- T2-21 **Claude Duet** — Standalone proactive-agent app that surfaces what needs attention and works in the background. Status: research preview (waitlist, US first). Since: 2026-10-21. Billing: included (shares plan limits). Source: https://claude.com/resources/articles/claude-duet

### Shared outputs: artifacts, docs, design

- T2-22 **Artifacts from Claude Code** — Live HTML/Markdown pages published to claude.ai; private, org or public sharing; editors; `/artifacts` gallery; Compliance API list/delete. Status: unstated. Since: unknown (artifact tool predates v2.1.209). Billing: included (output tokens). Source: https://code.claude.com/docs/en/artifacts
- T2-23 **Artifact runtime capabilities** — Published pages call viewers' claude.ai MCP connectors live, offer file downloads; admin toggle for artifact connectors. Status: unstated. Since: v2.1.209 (connector calls). Billing: included. Source: https://code.claude.com/docs/en/artifacts
- T2-24 **Artifact comments and Send to Claude** — Commenter role; `@claude` or Send to Claude routes a thread into the publishing session, which can reply on its own. Status: unstated. Since: v2.1.221 (read), v2.1.228 (auto-reply). Billing: included. Source: https://code.claude.com/docs/en/artifacts
- T2-25 **Artifact templates and storage (claude.ai)** — Docs, Slides, Design, Data; Sheets, Whiteboards, Motion in beta; personal or shared data storage up to 100 MB / 25,000 records; install as desktop app (beta). Status: GA (some templates beta). Since: 2026-09-16. Billing: included. Source: https://support.claude.com/en/articles/17153992-what-are-artifacts-and-how-do-i-use-them
- T2-26 **Claude Docs and its connector** — Living, co-edited documents; reaches Claude Code as the `claude.ai Claude Docs` connector; `@Claude` in comments requests edits. Status: unstated (on by default). Since: 2026-09-16. Billing: included. Source: https://support.claude.com/en/articles/16923645-get-started-with-claude-docs
- T2-27 **Claude Design, /design and /design-sync** — Visual designs and prototypes; `/design` drafts a canvas artifact; `/design-sync` publishes a React design system as a Design System artifact; standalone claude.ai/design closes 2026-12-14. Status: unstated. Since: 2026-04-17 (Labs), 2026-09-16 (in Claude). Billing: included. Source: https://support.claude.com/en/articles/14604416-get-started-with-claude-design

### Team channels and integrations

- T2-28 **Claude Tag (Claude in Slack)** — Tag `@Claude` in Slack; it works in an ephemeral sandbox with admin-set connectors, plugins, skills, channel memory and scheduled jobs; admin API. Status: beta (docs label "Public Beta"). Since: 2026-06-23. Billing: separate (org usage balance for channels; DMs on the member's seat). Source: https://claude.com/docs/claude-tag
- T2-29 **Connectors and the MCP directory** — Directory of remote MCP connectors plus custom remote MCP by URL; claude.ai connectors also load in Claude Code, Cowork, artifacts and scheduled tasks. Status: GA. Since: unknown. Billing: included. Source: https://support.claude.com/en/articles/11176164-use-connectors-to-extend-claude-s-capabilities

### Agent-builder platform (Claude API)

- T2-30 **Claude Agent SDK** — Claude Code's agent loop, tools, hooks, subagents, sessions and plugins as a Python/TypeScript library in your process. Status: GA. Since: unknown. Billing: separate (API key; claude.ai login not allowed for third-party products). Source: https://code.claude.com/docs/en/agent-sdk/overview
- T2-31 **Claude Managed Agents** — Hosted agent harness: agents, environments (cloud or self-hosted sandbox), sessions, events; multiagent orchestration, outcomes, memory stores, webhooks, scheduled deployments; dreams and MCP tunnels in research preview. Status: beta. Since: header `managed-agents-2026-04-01`; Bedrock 2026-12-01. Billing: separate. Source: https://platform.claude.com/docs/en/managed-agents/overview
- T2-32 **Dynamic workflows API** — Agents write multi-agent workflows server-side (`multiagent_20261001`). Status: beta. Since: 2026-10-09. Billing: separate. Source: https://platform.claude.com/docs/en/release-notes/overview
- T2-33 **Message threads** — Server-side conversation state; later requests send only new messages. Status: beta. Since: 2026-11-02. Billing: separate. Source: https://platform.claude.com/docs/en/build-with-claude/message-threads
- T2-34 **Memory tool** — Client-side `/memories` file tool Claude reads and writes across conversations; pairs with context editing and compaction. Status: GA (page status "stable"). Since: unknown (tool type `memory_20250818`). Billing: separate. Source: https://platform.claude.com/docs/en/agents-and-tools/tool-use/memory-tool
- T2-35 **Context editing and compaction** — Clear stale tool results from history (`context-management-2025-06-27`); server-side summary compaction, on demand since 2026-09-14. Status: beta. Since: 2025-06-27 header; 2026-09-14 on-demand. Billing: separate. Source: https://platform.claude.com/docs/en/build-with-claude/context-editing
- T2-36 **Files API and Skills API** — Upload files once and reference by ID; upload and version Agent Skills for API and Managed Agents use. Status: GA. Since: 2026-08-19 (GA). Billing: separate. Source: https://platform.claude.com/docs/en/build-with-claude/skills-guide
- T2-37 **Batch processing and prompt caching** — Asynchronous Message Batches at reduced cost; prompt caching with cache diagnostics (GA 2026-09-23). Status: GA (caching diagnostics); batch status not re-read this pass. Since: unknown. Billing: separate. Source: https://platform.claude.com/docs/en/build-with-claude/batch-processing
- T2-38 **MCP connector, MCP tunnels and tool runner** — Call remote MCP servers from the Messages API (`mcp-client-2026-09-15`); tunnels for private servers; SDK tool runner drives the tool loop. Status: beta (connector, tool runner); research preview (tunnels). Since: 2026-06-22 (tunnels). Billing: separate. Source: https://platform.claude.com/docs/en/agents-and-tools/mcp-connector
- T2-39 **Computer use and browser use API tools** — `computer_toolset_20260801` and `browser_toolset_20260801` for your own agents. Status: GA (computer use toolset). Since: 2026-08-19. Billing: separate. Source: https://platform.claude.com/docs/en/agents-and-tools/tool-use/computer-use-tool

### Plans, usage and administration

- T2-40 **Plans, usage credits and analytics/admin APIs** — Pro/Max/Ultra/Team/Enterprise seats with 5-hour and weekly windows; usage credits pay-as-you-go at API rates with spend limits (`/usage-credits`); monthly API credits on Max, Ultra, Team; analytics dashboard and contribution metrics (beta); Admin API (GA 2026-09-30), Usage and Cost Analytics API (beta 2026-10-29), Claude Code Analytics API, Enterprise Analytics API, Compliance API. Status: GA (mixed; noted inline). Since: varies. Billing: separate (credits). Source: https://code.claude.com/docs/en/costs

## Excluded from rows, with reason

- claude.ai consumer and vertical surfaces with no developer-orchestration overlap: Claude Meetings, Apple Watch, Personal Finance, Salesforce in Claude, Office add-ins, monthly recap. Listed in https://support.claude.com/en/articles/12138966-release-notes.
- Enterprise deployment plumbing (third-party providers, Claude apps gateway, managed settings, OpenTelemetry export): these are CLI configuration (T1) or infrastructure, indexed at https://code.claude.com/docs/llms.txt.
- Model launches and retirements: not features. Listed in https://platform.claude.com/docs/en/release-notes/overview.

## Contrary evidence and disagreements between sources

- Claude Tag status: the docs page carries a "Public Beta" label; the 2026-06-23 release-notes entry says "Available" for Team and Enterprise with no beta qualifier. Rows use the docs label.
- Computer use on Team and Enterprise: the CLI page says "It is not available on Team or Enterprise plans." The 2026-11-20 release-notes entry says computer use is in beta, rolling out gradually, for Team and Enterprise in Claude Desktop and web/mobile. Possibly different surfaces; not resolved.
- Cloud scheduled tasks: research preview in Claude Code, but GA in claude.ai chat and Cowork for Enterprise orgs with the unified experience. One admin toggle covers both.
- Claude Ship billing: secondary coverage disagreed on whether pricing was published; the official docs say token-billed through usage credits with admin spend limits, and promotional credits for eligible Enterprise orgs.
- Usage credits: the help article says credits apply to Pro, Max and Ultra; the Claude Code costs page and Claude Ship docs also describe org-level usage credits on Team and Enterprise. Both may hold (individual vs org credits).
- Dispatch: the Desktop and mobile docs say it is being retired and closed to new users, while the 2026-03-23 release-notes entry introduced improvements. Current state is retiring.

## Gaps (could not cite)

- **SendToProject / SendToProjectContext:** no official page, changelog line or doc names these tools. The Projects doc describes sending work through the project conversation only. Observed in this session's tool list; uncited.
- **RemoteTrigger:** the scheduled-tasks doc documents an HTTP API trigger with a bearer token, but no page read names a `RemoteTrigger` tool. The capability is cited (T2-14); the tool name is not.
- **`isolation: remote` for subagents:** not found in the cloud-sessions page (grep for "isolation" returned nothing). T1 owns subagent frontmatter; flagged here because it may route to T2-09 infrastructure.
- **DesignSync tool:** the `/design-sync` command is cited (T2-27); a tool named DesignSync is not.
- **Launch dates** for cloud sessions, Remote Control, Code Review, Chrome, IDE extensions and the Agent SDK were not found in the pages read.
- **Plan prices** (dollar figures) were seen only in search snippets of https://claude.com/pricing, not read from the page, so they are omitted.

## Seed check

Every T2 scope item from the brief is present: Claude Ship (section, T2-01 to T2-05); hosted Claude Code web and cloud sessions (T2-09), `isolation: remote` (gap, T1-owned), Remote Control on web, mobile and other machines (T2-12, T2-16); `/schedule` cloud routines (T2-14) and RemoteTrigger (capability in T2-14, tool name a gap); Code Review for GitHub with `@claude review` (T2-02), ultra cloud review and `/ultrareview` (T2-06); Artifacts: published pages, types, runtime capabilities, shared storage, comments, gallery (T2-22 to T2-25); Claude Docs connector (T2-26); Claude Design and design sync (T2-27); Projects (T2-13) and SendToProject (gap); Cowork (T2-20); Managed Agents (T2-31); Claude Agent SDK (T2-30); Claude Tag (T2-28); Claude in Chrome and the desktop built-in browser (T2-18, T2-15); computer use (T2-19); desktop and mobile apps (T2-15, T2-16); connectors and MCP directory (T2-29); API agent-builder features: memory tool, context editing and compaction, Files and Skills APIs, batch and prompt caching, MCP connector, tool runner (T2-34 to T2-38); Claude for GitHub Actions (T2-07); usage and billing surfaces: plans, usage credits, admin and analytics APIs (T2-40). Added beyond the seed: PR Steward, Claude Approvals, `/ship`, Claude Security, auto-fix, self-hosted environments, IDE extensions, Claude Duet, dynamic workflows API, message threads, computer/browser API tools. Row count: 40.
