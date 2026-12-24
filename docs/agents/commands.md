# Command reference (borg and drone)

Reference moved verbatim from the top-level CLAUDE.md.

### Commands

```
borg init                Launch the Queen: morning briefing + Claude session
borg / borg next         What needs attention? Switch to it.
borg next --line         ONE line, at most 80 columns, e.g. `▶ merge #440 · borg-collective · 4 waiting`.
                         Reads the cached glance line only (`<state root>/next-glance`): no Python, no
                         network, about 25 ms. The cache is written ONLY by `borg link`
                         (it alone sees chooser rows and manifest decisions), from the page's
                         own WAITING ON YOU items (`render.glance_line`), so the line names the
                         board's first WAITING ON YOU row.
                         Refreshed by every `borg link` (the Queen page, also `--local`; `/borg-link`
                         runs it). Missing cache: `borg: not looked yet`. Older than
                         5 minutes: the line plus ` · 37m old`. Older than 12 hours: `borg: board 3d
                         old`. Never `nothing waits` unless a full look found nothing.
                         The `parked` label: an open PR carrying a GitHub label named `parked` is
                         the human's, shown as `parked #N` with owner YOU, whatever its draft,
                         conflict, CI or review state. Without it a draft is `finish #N` and a
                         conflicting PR `resolve conflicts #N`, both AGENT. The label holds no
                         reason, so the row shows only the word. Create it once with
                         `gh label create parked -R <owner>/<repo>`.
borg claude              Resume the Queen session (continue most recent)
borg chores run [--base <ref>] [-C <path>]
                         Scan the branch diff for removed names still
                         mentioned in docs and comments (20 lines max),
                         print a five-line checklist, append a row to
                         chores-ledger.jsonl. Always exits 0. -C scans that repository
                         instead of the current directory; an unknown
                         option is named and ignored.
                         A separate read-only reviewer (claude -p,
                         sonnet, Read/Grep/Glob, 120 s cap) reads the
                         whole branch diff and prints up to 20
                         "path:line  finding" lines; on any failure one
                         line says why and the checklist stands alone.
                         BORG_CHORES_REVIEW=0 skips it. The ledger row
                         adds review, findings and cost_usd.
                         The hook borg-chores-gate.sh denies a
                         nanoprobe's first push once unless this ran.
                         BORG_CHORES_GATE=0 is off, =dry only logs.
borg recall archive [--quiet | --check]
                         Hard-link every ~/.claude/projects *.jsonl and
                         *.jsonl.superseded-* into <state root>/transcripts/
                         as <relative path>@<inode>, never dropping an
                         inode, then write .last-sweep.json. EXDEV exits 1
                         naming both paths. --quiet drops the success line.
                         BORG_TRANSCRIPT_ARCHIVE=0 disables it and the hook
                         borg-transcript-archive.sh (SessionStart,
                         PreCompact, SessionEnd; detached). Layout and
                         stamp: borg_core/recall/archive.py docstring.
                         --check runs the coverage canary instead of a
                         sweep: exit 1 with a headline line plus up to 3
                         example paths when a live transcript older than
                         the stamp still has link count 1, or the stamp is
                         over 24h old or missing; silent exit 0 when
                         healthy or switched off. `borg link --brief`
                         prints the headline as one line. See
                         borg_core/recall/canary.py.
borg canary --claude <binary>
                         Gate a Claude Code upgrade (bin/borg-canary): a
                         changelog grep against config/canary-terms.txt,
                         the offline suite, three live probes. Exit 0 =
                         safe. A flagged changelog line that was reviewed
                         and handled goes in config/canary-acks.tsv, one
                         row of 4 TAB-separated columns: version, 16-hex
                         sha256 fingerprint of the exact line (bullet
                         included), `fixed` or `not-affected`, and a
                         reason naming the change or evidence. An acked
                         line prints as acknowledged; an unacked match
                         FAILs; a reworded line FAILs again; a malformed
                         row or missing ledger FAILs. Header comment of
                         bin/borg-canary has the fingerprint command.
borg canary --gate-hash  Print one line: the sha256 (64 lowercase hex) of
                         the verdict inputs other than the candidate: the
                         ack ledger, config/canary-terms.txt and the HEAD
                         of BORG_HOME. Exit 0, no network, no claude. A
                         missing input hashes as empty and warns on
                         stderr. The heal script compares it to lift a
                         hold once borg changes.
borg canary fix --claude <abs binary> --report <abs report> [--retry]
                         After a failed canary: launch ONE detached
                         unattended `claude -p` worker
                         (bin/borg-canary-fix, prompt
                         config/canary-fix-prompt.md) in a worktree on
                         canary-fix/<version>, in its own session so
                         launchd cannot kill it. The worker edits and
                         commits only: it never pushes and never touches
                         GitHub. When it exits the wrapper pushes
                         exactly canary-fix/<version> (no force) and
                         runs `gh pr create`; a human merges. One
                         attempt per version: a live worker, state
                         pr_open or no_pr, or a PR in any state (closed
                         too) means no relaunch and exit 0 with the
                         reason; launch_failed may relaunch; --retry
                         overrides. `gh pr list` failing exits non-zero
                         and launches nothing. Worker flags: --model
                         sonnet, --max-budget-usd 3, acceptEdits, a
                         scoped --allowedTools list (git
                         add/commit/status/diff/log/show, bats, rg,
                         grep, shasum, printf, cut, ls, head, tail, jq
                         and bin/borg-canary-proof), --disallowedTools
                         (gh, git push, claude,
                         claude-tcc-heal, curl), a Bash sandbox
                         with no network, BORG_HOME set to the worktree.
                         Proof: bin/borg-canary-proof <candidate>
                         <report> <scratch> checks the changelog and the
                         failing bats files, never a live probe.
                         State: <state root>/canary/fix-<version>.json
                         with status
                         running|pr_open|no_pr|launch_failed, pr_url,
                         log, updated_at.
borg recall purge (--session <id> | --project <dir> | --all --yes) [--dry-run]
                         Remove archive names only, never anything under
                         ~/.claude/projects. --session: every name of
                         that session (main, superseded, subagents) in
                         all projects. --project: every name under
                         <archive>/<dir>/. --all: every name, the stamp
                         and the tombstones; exit 2 without --yes.
                         --session and --project record a tombstone in
                         <archive>/.purged.json so the next sweep (and
                         the canary) skips that session or project.
                         --dry-run lists and removes nothing. Prints one
                         "removed N archive names" line; exit 0 even when
                         nothing matched. See borg_core/recall/purge.py.
borg recall <terms> [--since D] [--until D] [--repo R] [--role user|assistant|tool] [--raw]
                         Search past sessions (R2b): at most 5 cards and
                         2 KB, ranked by FTS5 bm25. A single term over 5%
                         of rows is refused (match count plus the newest
                         5, unranked). A tripped 250 ms query deadline
                         reruns on the newest rows (header says so).
                         Logs query, refused, rewrite and rebuild events
                         and zero_hit / reworded misses. A missing or
                         outdated catalog prints the rg recipe and spawns
                         `rebuild`. See borg_core/recall/query.py, cli.py.
borg recall show <pointer> [--context N]
                         One record, the user prompt before it and the
                         assistant reply after it, 4 KB. Logs a show event.
borg recall rebuild      Full rebuild of the catalog from the archive.
borg recall stats [--weeks N]
                         Usage metrics from usage.jsonl (usage.stats_text),
                         including the four data-review numbers.
borg recall reviewed     Mark the day-7 data review done; clears the
                         briefing line (health.mark_reviewed).
borg recall bench [--scale N]
                         Time the query paths on a copy of the real
                         catalog with its rows repeated N times; prints
                         each path against its bound. Required in a PR
                         that changes the schema, extractor or ranking.
borg link [repository]   ONE renderer, TWO pages, chosen by scope.kind
                           Queen root: the cross-repository overview
                           Inside a registered path: strictly that ONE directory's page
                             (AC2's "same spine" was reversed 2026-10-13)
                           Anywhere else: a short "not a registered repository"
                             hint (`borg add`, `borg link --overview`), exit 0
                             — and `--brief`, which prints prose instead
                           --overview Force the Queen view from any directory
                           --stacks  Draw every open stack (with a repository, its stacks)
                           --merged  Add merged stacks (implies `--stacks`)
                           --full    With the Queen view: no page budget
                                     (default: 43 lines outside the board,
                                     100 columns, QUEUED as a count,
                                     STACKS the open stacks, 12 lines). Human page only; --json same
                           --brief   Same document, same sweep, PROSE not the seven
                                     sections (AC1). Falls back to the real page.
                           --refresh Regenerate summaries
                           --all     Include archived repositories
                           --local   Opt down from the NETWORK sweep — no adapter, no `gh`. NOT
                                     "no subprocess": repository scope still forks one
                                     `git remote get-url origin` for the slug, because manifest
                                     selection cannot happen without it. cli._grid states it in TWO
                                     paragraphs, not one — "THE SLUG COSTS" and "`--local` IS
                                     CHECKED HERE" — and test_grid's
                                     test_local_forks_nothing_in_orchestrator_scope_and_only_the_slug_in_repository
                                     asserts the exact argv (verified by mutation: delete the fork
                                     and it goes red). Repository scope also
                                     forks one `git --no-optional-locks
                                     status --porcelain` for the dirty count,
                                     pinned in the same test. The
                                     `tmux list-panes -a` every invocation
                                     pays (session status) is unaffected by
                                     the flag. No hot loop is left behind it; the one
                                     automated caller is skills/borg-switch's
                                     `borg link --local --all --overview`
                           --json / --porcelain  the two machine surfaces
                           --deep    Parsed and IGNORED since AC2; kept for borg.zsh's positional
                                     `link` arm, the one live caller (`_link_py_args=(--deep)`)
borg switch [query]      fzf picker → tmux window switch
borg scan                Auto-discover from session history
borg add [path] [--name <n>]  Register a repository (a re-add keeps an existing `tmux_window`; a path
                         already registered under another name is a no-op, or exit 1 with --name)
borg rm <repository>     Unregister
borg focus               Zoom current pane / repository window
borg pin / unpin         Pin (or unpin) a repository to the top of borg link
borg window <p> [short]  Show or set a repository's short tmux window name (registry `tmux_window`; derived <= 10 chars from the most distinctive segment, see cli-rules.md)
borg reap / reap-worktrees  Status is derived, so reap writes none; clean stale nanoprobe worktrees
borg reap [--drop-missing]  Also list registry entries whose directory is gone; the flag drops them (registry only)
borg recon --json        Machine surface only: reconciled sweep JSON (bare `recon` retired; use link)
borg recon --adapters    List the source adapters discovered on this machine
borg nanoprobes (np)     List recent ephemeral subagent runs
borg nanoprobe-log <id>  Fetch the transcript/summary for a nanoprobe run
borg spend               Summarize accurate token spend from ~/.claude/token-spend.jsonl
borg spend --session <id>  Live cost report for one session read from
                         its transcripts (borg_core/spend): total,
                         main vs agent (agents at any depth under
                         subagents/, workflow-nested included), active
                         hours (distinct UTC hours with a main
                         request), cold rewrites by cause, PRs
                         opened; --since/--until (request start, UTC
                         ISO), --json, --projects-dir, --cross-check
                         (vs gh pr list, only in the repositories the
                         transcripts opened PRs in, newest 200 each,
                         window runs from the first request to the
                         last tool return of any tool, widened by 5
                         minutes at each end for clock skew between
                         the transcript and GitHub's created_at).
                         A PR opens when a Bash call that shlex reads
                         as `gh pr create`, `gh pr new` or a `gh api`
                         POST to .../pulls (a body flag or --input
                         with no -X, or -X POST; past wrappers, in
                         `bash -c` after a shell, `eval`, `$(...)`,
                         backticks, `\` continuations, line by line,
                         a multi-line quoted --body one line, `#`
                         comments dropped) returns its URL. A
                         Wrappers are a fixed set, frozen by #580:
                         exec command env { if then elif else do
                         while until ! time sudo timeout, plus
                         assignments, dash flags, `-u NAME` after env
                         or sudo only, and one-word timeout durations.
                         Shapes outside the set (timeout -k/-s, sudo
                         -g, env -C, exec -a, nohup, nice, coproc,
                         redirect targets named sh/bash/zsh) are not
                         counted, by design; --cross-check carries them.
                         A call counts at most as many PRs as it holds
                         creates (any number when a loop, function,
                         xargs or find -exec wraps the create; read
                         from command words, never from a comment,
                         title or body), from the create's
                         own output: a line
                         that is only the PR URL, or the top-level
                         html_url of the POST's JSON, never a link in
                         its body. A call that also runs another gh
                         command that prints a PR URL (pr view, edit,
                         list, status, api, search) counts none, as
                         the create's line cannot be told from it.
                         A URL after "already exists:" is dropped.
                         The `pr-link` records are not used: they
                         also name PRs a session only returned to. A
                         create hidden in one quoted word (`env -S`,
                         `printf | bash`, a here-string) is not seen;
                         so is a graphql createPullRequest;
                         --cross-check lists them and the undercounts.
                         A line shlex cannot read (a quote never
                         closed) counts nothing: no create, no loop,
                         no other gh command; a call whose create
                         is on such a line counts 0, and
                         --cross-check shows the gap. Heredoc body
                         lines are data, never read as commands,
                         unless the line has a shell (bash, sh, zsh)
                         in command position, after | ; && || { if
                         then elif else do while until ! time sudo
                         timeout exec command or env (-u NAME) (bash
                         <<EOF, | bash); a
                         shell name as an argument does not count,
                         but a later `&& sh x` on the line does
                         (overcount). An opener is a `<<` shlex
                         returns outside quotes and outside ((...)),
                         also glued to punctuation ()<<); its
                         terminator is the next word that is not -
                         (<<- EOF), the exact line (tabs stripped
                         for <<-). An escaped \$( in double quotes
                         is literal. A `{` is a
                         function body only after name() or
                         function name; a `{` on the next line is
                         not seen (undercount).
                         Known misses:
                         a quoted command handed to a fan-out tool
                         without `sh -c` (parallel 'gh pr create
                         -H {}' ::: a b); gh subcommands other than
                         pr view/edit/list/status that print a bare
                         PR URL line (gh issue view body). A non-gh
                         command that prints a PR URL (echo "$url",
                         cat urls.txt) is capped only by the create
                         count.
                         Cold-cause timing leaves out tools that wait
                         on a person (AskUserQuestion, ExitPlanMode),
                         every call that returned before the person
                         answered, and the person's time inside a
                         later call that returned after the answer;
                         a non-read-only Bash call listed before the
                         question ran before it and keeps all its time;
                         a Bash call held at a permission prompt
                         looks like a long command and still counts
                         as one
borg doctor              Environment/dependency health check
borg setup               Install/refresh hooks, skills, agents, tmux keybinding
                         Adds BASH_MAX_OUTPUT_LENGTH=12000 and CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS=8000 to
                         ~/.claude/settings.json .env only when absent; never overwrites a value.
borg setup --statusline  OPT-IN, and the only thing that run does: copy bin/borg-statusline to
                         ~/.claude/borg-statusline.sh and set `statusLine` in ~/.claude/settings.json
                         to it (line 1 `borg next --line`, line 2 model and context). Other keys are
                         kept; a second run changes nothing; a `statusLine` that is not borg's is
                         refused unless `--force`. `--statusline=off` removes borg's key and script.
                         Plain `borg setup` never writes `statusLine`.
                           NOT launchd — plists are installed by install.sh only, which calls
                           `borg setup` at the end. A new launchd job needs an install.sh run.
                           `borg setup` warns (one line, never installs) when a shipped agent is not loaded.
borg store-secret        Patch a repository's secrets.zsh with a new keychain export
borg down                Tear down everything: windows, containers, shared stacks (`sever` retired)
borg tidy                Housekeeping pass over registry/checkpoints; `--cairn-leftovers [--dry-run]`
                           backs up then deletes cairn's machine-local files
borg plan <verb>          Plan helpers a skill calls by name (no sourced lib): slug, children, directive, next, unlink-shipped
borg handoff write|check  The Queen's one-PR-thread handoff: `write` renders, lints and writes `<repository>/.borg/checkpoints/<stamp>-queen.md`; `check <file>` lints one
borg color / image       Cosmetic repository registry fields (tmux color, session image)
borg version             Print BORG_VERSION
borg help                Full command reference

drone up [repository]        Start container + tmux window
                             --ssh / --no-ssh switch SSH agent
                             forwarding on / off for this repository
                             (off by default; registry ssh_agent)
drone down [repository]      Stop container + remove window
drone claude [repository]    Launch Claude in repository window
drone cortex [repository]    Launch Cortex Code in repository window
drone sh [repository]        Shell into container
drone exec [repository] [--worktree <path>] -- <cmd>
                             Run a command inside the devcontainer
                             (never on host); --worktree or a cwd
                             under the nanoprobe worktree root runs
                             it in that worktree
drone restart [repository]   Restart container
drone rebuild [repository]   Rebuild + restart container
drone fix [repository]       Repair a broken container/window state
drone feature <repository> <branch>
                             Create a git worktree on <branch> + open
                             its dev window/container
drone toggle [repository]    Toggle the optional 3rd side pane (2 ↔ 3)
drone pane <direction>       Split the calling pane
                             top|bottom|left|right (devcontainer-aware).
                             Two panes per window: with a side pane open
                             it reuses that pane, unzooms the window if
                             it is zoomed (so the pane is visible), and
                             prints its id
drone scaffold --supabase|--supabase-shared <dir>
                             Generate a devcontainer + borg-hooks for
                             Supabase
drone doctor                 Flag registered composes that mount the
                             whole home dir (/host-home), ~/.config/gh,
                             or host config (gitconfig, zsh, nvim,
                             dotfiles claude) without :ro; exit 1 on a
                             /host-home mount, or on a read-write config
                             mount when DRONE_DOCTOR_STRICT=1. Also
                             lists compose lines that still mount the
                             SSH agent socket or set SSH_AUTH_SOCK
drone link                   Alias for borg link (this directory's page)
```

### Helper script (not a borg subcommand)

`borg-linkup-all [tmux-session]` (default session `borg`, installed to `~/.claude/bin` by `borg setup`, source `bin/borg-linkup-all`): from the orchestrator, sends each drone's claude pane the instruction to run /borg-link-up, write its checkpoint and then stop. It skips the `orchestrator` and `ducky` windows and windows with no `claude` pane, and exits 1 when the tmux session does not exist.

### tmux status segment (for the dotfiles repo; serves Claude Code and Cortex alike)

`borg next --line` is one cheap read, so tmux can poll it. Put this in `status-right` (dotfiles `tmux.conf`, not edited here):

```
set -g status-interval 15
set -g status-right-length 120
set -ag status-right '#(borg next --line) '
```

`#(...)` runs through `/bin/sh` with tmux's PATH, so use the absolute path to `borg` (`~/.local/bin/borg`) if it is not on it. The line is plain text with no colour codes.
