# Installing or upgrading borg on any machine

A runbook for installing borg on a fresh machine, or for bringing a machine from an older borg to the current release. It is the only setup page: the old `docs/work-machine-setup.md` was folded into section 3 on 2026-12-11. It is written so that a person, or a Claude Code session with no other context, can follow it top to bottom. The GitHub release notes for each version describe what changed; this page holds the per-machine steps, and a future release that needs anything from you adds a row to the migration table in section 5 instead of rewriting the notes.

This page was last checked against release 0.9.25 and main at fd057f36.

## 1. Who this is for and how to use it with Claude Code

Use this page if you run borg on more than one machine, if a machine fell behind, or if you are setting borg up somewhere new.

How borg is installed: it ships in two forms that share one version number. The CLI (`borg`, `drone` and the helper commands in `~/.local/bin`) runs from a source clone of borg-collective through symlinks that `install.sh` makes, so pulling that clone updates it. The copies that `borg setup` makes under `~/.claude` (hooks, bin utilities, libraries) and the launchd agents that `install.sh` writes change only when `borg setup` or `install.sh` runs again. The Claude Code plugin (hooks, skills and agents) loads from the `borg-collective/` folder of a claude-plugins clone, which Claude Code reads as a local-folder marketplace and `borg setup` rebuilds from source. The plugin registers the hooks, so without it no borg hook fires. Homebrew installs only the prerequisites; there is no Homebrew formula for borg.

To have a Claude Code session do the work, start a fresh session on the target machine and give it the raw URL of this file and nothing else: https://raw.githubusercontent.com/noah-goodrich/borg-collective/main/docs/upgrading.md. This page is the whole brief.

If you are a Claude Code session that was handed this page: follow it top to bottom under the standing rules below. Do section 2, then section 3 on a fresh machine or section 4 on a machine that already has borg, then (on a machine that already had borg) every row of section 5 that applies, then section 6. End by showing the person the output of the three commands in section 6 and, on a machine that already had borg, give them the one thing in section 5 that only they can do (the 0.9.12 update order names it).

Standing rules for that session (a person following the page by hand should keep them too):

- Work through the page in order, one step at a time. Run each step as a plain command and show its output before moving on.
- Stop at the first failure and report it. Do not improvise a workaround.
- Never force-push and never discard local changes. If a step needs a file out of the way, stash it with a name (`git stash push -m "<what and why>"`) and say so.
- Ask before running `install.sh` on a machine that already has borg.
- The dotfiles installer (section 4, step 0) is the person's to run, never yours: it types into every tmux pane, including the one you are in.
- Never edit files outside the checkouts named in section 2 (borg-collective, every local-folder marketplace checkout and dotfiles). On a fresh machine, the installs in section 3, step 0 are the person's to approve one at a time. The exceptions are `install.sh` and `borg setup`, which write under `~/.local/bin`, `~/.claude`, `~/.config/borg` and `~/Library/LaunchAgents`; the git identity and Keychain entries of section 3, step 2, whose values the person supplies; the dotfiles installer that the person runs in section 4, step 0, and the stack migration in section 5, which moves manifest files inside the repositories that `borg link` names, using `borg stack migrate` only, and which asks the person before committing in each one.
- If a command prompts for input (for example `borg setup` asking for a git identity, or `install.sh` asking whether to install the plugin), stop and ask the person what to answer.

## 2. Facts to collect first

In the commands below, `<BORG>` is the borg-collective checkout, `<PLUGINS>` is the plugin mirror checkout (a clone of the claude-plugins repository), `<DOTFILES>` is the dotfiles checkout (normally `~/.config/dotfiles`), and `<MARKETPLACE>` is the name of the Claude Code marketplace that serves it. Collect these five facts before changing anything. Every marketplace whose source is a local folder is a `<PLUGINS>`-style checkout to pull in section 4, so collect all of them, not only the one that serves borg-collective.

- Installed version: `borg version`. A good answer is a version number such as `0.9.5`. "command not found" means this is a fresh machine, unless `ls ~/.local/bin/borg` finds a link (then borg is installed but `~/.local/bin` is not on `PATH`: ask the person). On a fresh machine, stop collecting facts here and go to section 3; the other facts are for a machine that already has borg.
- Where the installed borg lives: `command -v borg | xargs readlink -f`. A good answer is a path ending in `borg.zsh` inside a borg-collective checkout. The directory holding it is `<BORG>`. Pulling that checkout is what upgrades borg.
- Where the plugin mirror is and which marketplace serves it: `claude plugin list` and `claude plugin marketplace list`. In the first, find the `borg-collective@<MARKETPLACE>` entry; its `Read from:` line is the mirror directory, and its parent directory is `<PLUGINS>`. In the second, the same marketplace name appears with a `Source: Folder (...)` line pointing at `<PLUGINS>`. If the source is a GitHub repository instead of a folder, there is no local `<PLUGINS>` checkout to pull; see the troubleshooting entry for a stale marketplace. Repeat this for every other marketplace in the second listing whose source is a folder. The possible second one is `claude-plugins-private` (`~/dev/claude-plugins-private`), served as the `noah-private` marketplace for employer-specific skills; on 2026-12-11 its manifest on GitHub listed no plugins, so a machine without it is normal (section 3, step 4). Call each such checkout `<PLUGINS-2>` and so on, and treat them like `<PLUGINS>` below, except that only `<PLUGINS>` holds the generated `borg-collective/` mirror.
- Whether either checkout has uncommitted changes: `git -C <BORG> status --short --branch` and `git -C <PLUGINS> status --short --branch`. A good answer is the branch name (normally `main`) with no file lines. Modified files under the `borg-collective/` directory of `<PLUGINS>` are expected and are handled in section 4. Any other modified file is the person's own work: leave it alone. If `<BORG>` is not on `main`, stop and ask.
- Where the dotfiles checkout is and whether it is current: `readlink ~/.config/tmux/tmux.conf`. A good answer ends in `dotfiles/tmux/tmux.conf`, and the directory above `tmux/` is `<DOTFILES>`. If it is not a link, the machine never ran the dotfiles installer: step 0 of section 4 still applies, after cloning `https://github.com/noah-goodrich/dotfiles` to `~/.config/dotfiles` if that directory is missing (it is a private repository, so `gh auth status` must succeed first; if it does not, ask the person to run `gh auth login`). Then run `git -C <DOTFILES> status --short --branch`. A good answer is `main` with no file lines. A modified `tmux/tmux.conf` is expected on a machine that ran an older `borg setup`, and step 0 handles it. Any other modified file is the person's own work: leave it alone.

## 3. Fresh machine

Do these in order. A fresh machine starts at the current release, so it skips the migration rows of section 5. Before section 6, read "What `borg doctor` should show after 0.9.9" in section 5, because a fresh machine shows the same doctor rows.

0. Install the prerequisites (Apple Silicon or Intel macOS):

   - The Xcode Command Line Tools: `xcode-select --install`.
   - Homebrew (https://brew.sh), at its default prefix: `/opt/homebrew` on Apple Silicon, `/usr/local` on Intel. borg's launchd agents run with a fixed `PATH` (the usage watch, memory gate, PR watch and extension agents get `/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin`, and the other agents' scripts set a similar one), so they cannot see a Homebrew installed anywhere else.
   - The packages, a GitHub sign-in (the dotfiles clone in step 1 and the `claude-plugins-private` clone in step 4 are private), and the Claude Code CLI, started once so the person can sign in:

```
brew install git gh jq fzf tmux fswatch python neovim
gh auth login
curl -fsSL https://claude.ai/install.sh | bash
claude
```

   A Claude Code session following this page already has the CLI, so it skips the last two lines.

   What each package is for:

   - `jq`, `fzf` and `tmux` are required. `install.sh` installs them itself when they are missing.
   - `fswatch` is required by the notification daemon. `install.sh` installs it when it is missing.
   - `gh` runs every PR and CI feature. `borg doctor` fails a `gh` older than 2.97.0.
   - `python` gives borg the `python3` 3.11 or newer it needs: `borg next` and `borg link` import `datetime.UTC`, and the model guards fail open without `python3`. Nothing checks the version, so an older one fails with an `ImportError`. The repository tests on 3.14. `borg.zsh` replaces `PATH` with its own (`$HOME/.local/bin:/opt/homebrew/bin:...:/usr/bin`), so Homebrew's python wins over the Xcode one. A tool installed elsewhere (pyenv, nvm, a corporate python) is invisible to borg unless `BORG_PATH_PREFIX` names its bin directory.
   - `neovim` is optional. `borg setup` offers to install it.
   - The Claude Code CLI must be signed in: `borg doctor` makes a real headless `claude -p` call, and `borg scan` (step 3) calls `claude` too. The account needs Opus at `xhigh` effort, plus Sonnet and Haiku (see "Model tiers" at the end of this section).
   - A container runtime, only if you will use `drone` (devcontainers); borg itself runs without one. The code calls `docker` and nothing else, so Docker Desktop and OrbStack work as they are, and Podman works through its `docker` compatibility. Podman's VM does not start at login: run `podman machine start` after every reboot, before `drone up`.

1. Clone the repositories. borg builds its plugin mirror into `claude-plugins` under the workspace root, which is `~/dev` unless `BORG_ORCHESTRATOR_ROOT` says otherwise, so keep both public clones in `~/dev`. The dotfiles repository is private, and the clone must be at or after noah-goodrich/dotfiles#31: an older installer aborts when `~/.claude/settings.json` does not exist, which is the case on a fresh machine.

```
mkdir -p ~/dev
git clone https://github.com/noah-goodrich/borg-collective \
  ~/dev/borg-collective
git clone https://github.com/noah-goodrich/claude-plugins \
  ~/dev/claude-plugins
git clone https://github.com/noah-goodrich/dotfiles \
  ~/.config/dotfiles
```

2. The dotfiles. Have the person run `bash ~/.config/dotfiles/install.sh` themselves, as section 4, step 0 describes (it types into every tmux pane, so never from a session's own pane). Because `claude` is installed, it also registers the `noah-local` marketplace from `~/dev/claude-plugins` and installs every plugin in it, borg-collective included. Then do only the identity steps of the dotfiles repository's own `docs/work-machine-setup.md`: the machine's git email in `~/.gitconfig.local`, and on a work machine its `NEXUS_HOST` Keychain entry. Skip that guide's pull and installer steps, which steps 1 and 2 here already cover. Secrets go in the Keychain, with the service name equal to the environment variable that the dotfiles' `zsh/secrets.zsh` exports. borg itself reads none of those secrets. Store an Anthropic key for SDK scripts as `ANTHROPIC_SDK_KEY`, never as `ANTHROPIC_API_KEY`: Claude Code uses `ANTHROPIC_API_KEY` when it is set, and would bill that key instead of the subscription. The dotfiles `CLAUDE.md` imports `~/.claude/borg-managed.md`, which only `borg setup` writes, so that import dangles harmlessly until step 3.

3. Run `./install.sh` from inside the borg-collective checkout. Run it as `./install.sh` (it is a zsh script), never with `sh`. It does three things:

   - It links `borg`, `drone`, `borg-notifyd`, `borg-vinculum-watch`, `borg-cortex-watch`, `borg-usage-watch` and `borg-memory-gate` into `~/.local/bin`, as symlinks into the checkout.
   - It writes and loads the launchd agents into `~/Library/LaunchAgents/`: the notification daemon, the Cortex wake agent, the usage watch, the hourly reaper, the daily memory gate and the resume watcher, plus any `.plist.tmpl` extension templates in `~/.config/borg/extensions/launchd/`. It writes the PR watch too, but arms it only with `BORG_PR_WATCH_ENABLED=1`. Labels are `<prefix>.borg.<agent>`, where the prefix comes from `LAUNCHD_LABEL_PREFIX` or the first line of `~/.config/launchd-prefix`, and are plain `borg.<agent>` with neither. Extension labels are `<prefix>.<name>`, or `local.<name>` with no prefix.
   - It runs `borg setup`, which can ask for a git identity and offer to install neovim (stop and ask the person what to answer, as section 1 says). `borg setup` copies `bin/` into `~/.claude/bin` (copies, so a later change to `bin/` needs another `borg setup`), writes `~/.claude/borg-managed.md` and `~/.config/borg/config.zsh`, rebuilds the plugin mirror in `~/dev/claude-plugins/borg-collective/`, and fills the registry from past Claude Code and Cortex sessions with `borg scan`. That scan also writes a one-line summary per repository by calling `claude` (Haiku), so it can take a few minutes on a machine with many past sessions.

   Switches go on the same command line, for example `BORG_USAGE_WATCH=0 ./install.sh`. `BORG_USAGE_WATCH=0` leaves out the usage watch, which samples `claude -p "/usage"` every 60 to 120 seconds without calling a model, so it costs nothing. `BORG_RESUME_WATCH=0` leaves out the resume watcher. Never set `BORG_EVAL_SWEEP=1` on a work machine (section 5, the 0.9.14 update order).

   When it does not find the plugin, it ends with "Install it now? [y/N]": answer `N` and do step 4. If it warns that `~/.local/bin` or `~/.claude/bin` is not on `PATH`, ask the person before editing their shell profile. The check reads the current shell, so the warning repeats until a new shell starts, even after the profile is fixed.

4. Check the plugins:

```
claude plugin marketplace list
claude plugin list
```

   `noah-local` should show `Source: Folder (.../dev/claude-plugins)`, and `borg-collective@noah-local` should be in the plugin list. If the marketplace is missing (the dotfiles installer ran before `claude` was installed), add it and install the plugin:

```
claude plugin marketplace add ~/dev/claude-plugins
claude plugin install borg-collective@noah-local
```

   The marketplace name is the `name` in `~/dev/claude-plugins/.claude-plugin/marketplace.json`; it is `noah-local`, the name the dotfiles installer hard-codes.

   Personal skills ship as plugins, not as folders dropped into `~/.claude/skills`: public ones in `claude-plugins` (`noah-local`), employer-specific ones in the private `claude-plugins-private` repository (marketplace `noah-private`). The dotfiles installer does not register `noah-private`. On 2026-12-11 its manifest listed no plugins. Clone it and count:

```
git clone https://github.com/noah-goodrich/claude-plugins-private \
  ~/dev/claude-plugins-private
jq '.plugins | length' \
  ~/dev/claude-plugins-private/.claude-plugin/marketplace.json
```

   If the count is 0, stop here for this marketplace. Otherwise run `claude plugin marketplace add ~/dev/claude-plugins-private`, then `claude plugin install <name>@noah-private` for each plugin the manifest lists.

5. Run section 6 and show the person its output. Then ask them to restart every open Claude Code session, this one last: a running session keeps the hooks and skills it loaded at start. After that, `borg link` shows the front page and `borg init` starts the Queen session.

Model tiers. `borg init`, `borg claude` and `drone up` start `claude --model ${BORG_CLAUDE_MODEL:-opus} --effort ${BORG_CLAUDE_EFFORT:-xhigh}`; set those two variables to change the tier. The plugin's model guard (`hooks/borg-agent-model-guard.sh`) denies Agent spawns that are untyped, `general-purpose`, `Explore`, `Plan` or not on its allowed list, and the Workflow guard (`hooks/borg-workflow-model-guard.sh`) denies a Workflow script unless every `agent()` call names an allowed agent type or pins a Sonnet or Haiku model with a low, medium or high effort; it also denies a script it cannot parse. `BORG_AGENT_MODEL_GUARD=0` and `BORG_WORKFLOW_MODEL_GUARD=0` turn them off. Both guards skip the check, and so allow everything, when `python3` is not on `PATH`.

## 4. Existing machine: the normal upgrade

Do these in order, after section 2.

0. Bring the dotfiles current first. The dotfiles repository carries the tmux, Ghostty, zsh, git and Neovim config, the global `~/.claude/CLAUDE.md` rules and Cortex's `RULES.md`, and several recent borg features lean on it: clickable PR links need a tmux setting, the tmux status line shows the `borg next --line` glance, and the Cortex link rule lives in `RULES.md`. Older `borg setup` runs also edited the dotfiles tmux config in place, so pull dotfiles before borg.

   1. Run `git -C <DOTFILES> status --short --branch`. If `tmux/tmux.conf` is modified, stash it by name: `git -C <DOTFILES> stash push -m "pre-upgrade tmux binding appended by borg setup" -- tmux/tmux.conf`. The current dotfiles carries that binding itself, so nothing is lost. Leave every other local change alone.
   2. Run `git -C <DOTFILES> pull --ff-only`. If it refuses, stop and report.
   3. Tell the person to run `bash <DOTFILES>/install.sh` themselves, in a terminal tab that is not a tmux pane running Claude Code, Cortex or an editor. It types `source ~/.zshrc` and Enter into every tmux pane, and it can take several minutes when Docker is installed, because it builds the base devcontainer image. It re-links the tmux, zsh, git, Neovim and Ghostty config and the global `~/.claude/CLAUDE.md` (a file that was in the way is moved to `~/.dotfiles-backup/<timestamp>/`), copies the dotfiles-owned hooks and slash commands into `~/.claude`, links Cortex's `RULES.md`, pulls `<PLUGINS>` and re-registers the plugin marketplace (it removes and re-adds it under the hard-coded name `noah-local`). A dotfiles checkout at or after noah-goodrich/dotfiles#31 does not touch `~/.claude/settings.json`, and step 2 pulls it before the installer runs. An older dotfiles revision still ran a settings merge whose template was deleted: it printed a jq error that names `claude/code/settings.json`, followed by "settings.json merged", and left an empty `~/.claude/settings.json.tmp.<pid>` and the real file alone; that is harmless. The machine's own git identity lives in `~/.gitconfig.local`, which the installer never overwrites; the dotfiles repository's `docs/work-machine-setup.md` says how to set it.
   4. If the person says the installer moved a `~/.snowflake/cortex/RULES.md` of their own into `~/.dotfiles-backup/`, ask whether any rule in it belongs in the dotfiles copy, because the linked file replaces it.
   5. Re-read the tmux config, then re-attach: `tmux source-file ~/.config/tmux/tmux.conf`, then detach (`Ctrl+Space d`) and attach again. tmux reads the hyperlink setting when a client attaches. Check with `tmux show-options -s | grep hyperlinks` (one line naming `xterm-ghostty:hyperlinks`) and, after re-attaching, `tmux list-clients -F '#{client_termfeatures}'` (the output contains `hyperlinks`).

a. Stash, never discard, any modified files inside the plugin mirror directory of `<PLUGINS>`. They are generated files from an earlier local build of the mirror and they block the pull (`borg setup` rebuilds that mirror from source on every run). Leave every other local change alone, in every local-folder marketplace checkout: if `git -C <PLUGINS-2> status --short` shows modified files, stash them by name too, or stop and ask.

```
git -C <PLUGINS> status --short -- borg-collective
git -C <PLUGINS> stash push \
  -m "pre-upgrade generated mirror files" -- borg-collective
```

   If the first command prints nothing, skip the second. Tell the person what was stashed.

b. Pull the borg checkout and every local-folder marketplace checkout, fast-forward only. If any pull refuses, stop and report; do not merge or reset.

```
git -C <BORG> pull --ff-only
git -C <PLUGINS> pull --ff-only
git -C <PLUGINS-2> pull --ff-only
```

   Omit the last line on a machine with no second local marketplace.

c. Check what each plugin will load. A plugin from a local-folder marketplace (an entry's `Read from:` line points into a checkout on this machine) is read from its folder, so the pull in step b already updated it. `claude plugin update` is a no-op for these: it prints "read from its folder ... nothing to update. Edits there take effect at the next session start or /reload-plugins." Skip it for folder sources; step e restarts the sessions that apply the change. The marketplace checkout carries all of its plugins, and a release of the mirror can bump several at once, so check every plugin installed from each local-folder marketplace (for example `<name>@noah-private`, when that marketplace lists any plugins), not only borg-collective:

```
claude plugin list
```

   Each folder-sourced entry should show the version in its own `.claude-plugin/plugin.json` under `<PLUGINS>`. A different version means the pull in step b missed that checkout. Only a plugin from a marketplace served from GitHub needs the update, once per `<name>@<marketplace>` entry (`claude plugin marketplace update <MARKETPLACE>` first), and it says to restart to apply:

```
claude plugin update <NAME>@<MARKETPLACE>
```

   `autoUpdate` on a marketplace is best-effort and has been seen not to fire, so do not rely on it: the version check in section 6 is the gate.

d. Refresh what borg installs, right away, before anything else runs against the registry. `borg setup` refreshes the hooks, the bin utilities and the tmux binding (a no-op once step 0 is done, because the dotfiles config already has it), migrates an old registry key (section 5), and rebuilds the local plugin mirror. When `cortex` is on `PATH` it also registers borg's Cortex hooks, copies borg's six agents into `~/.snowflake/cortex/agents/` and registers the skills with Cortex. Skills and agents ship through the plugin in the previous step. Run the installed `borg` from any directory, but never from a git worktree of borg-collective, because that registers skill paths under the worktree:

```
borg setup
```

e. Restart every open Claude Code session and every open Cortex session. A running session keeps the hooks and skills it loaded at start, so it can report the new version while still running old code. A resumed conversation (`claude --resume` or `claude --continue`) loads the new instruction and skill files but keeps the old context. For a fresh conversation, start `claude` without a resume flag, or open a managed window with `borg init` or `drone up`. A session following this page asks the person to restart every other session now, runs step f and section 6 itself, and asks to be restarted last.

f. Check the install with `borg doctor`, then read what it should show in section 6.

Then do section 5 and section 6.

## 5. Post-upgrade migrations

Find the row for the version you started from. If you skipped several releases, do every row from your version up to the current one, oldest first.

| Upgrading from | Required steps |
|----------------|----------------|
| 0.9.5 or earlier | Stack manifests, below |
| Before 0.9.4, or never ran install.sh | Launchd agents, below |
| 0.9.6 | None |
| 0.9.7 | Registry key, below |
| 0.9.8 | 0.9.9 update order, below |
| 0.9.9 | 0.9.10 update order, below |
| 0.9.10 | 0.9.11 update order, below |
| 0.9.11 | 0.9.12 update order, below |
| 0.9.12 | 0.9.13 update order, below |
| 0.9.13 | 0.9.14 update order, below |
| 0.9.14 | 0.9.16 update order, then 0.9.17 to 0.9.25, below |
| 0.9.15 | 0.9.16 update order, then 0.9.17 to 0.9.25, below |
| 0.9.16 | 0.9.17 update order, then 0.9.18 to 0.9.25, below |
| 0.9.17 | 0.9.18 update order, then 0.9.19 to 0.9.25, below |
| 0.9.18 | 0.9.19 update order, then 0.9.20 to 0.9.25, below |
| 0.9.19 | 0.9.20 update order, then 0.9.21 to 0.9.25, below |
| 0.9.20 | 0.9.21 update order, then 0.9.22 to 0.9.25, below |
| 0.9.21 | 0.9.22 update order, then 0.9.23 to 0.9.25, below |
| 0.9.22 | 0.9.23 update order, then 0.9.24, 0.9.25, below |
| 0.9.23 | 0.9.24 update order, then 0.9.25, below |
| 0.9.24 | 0.9.25 update order, below |

Cortex hooks: 0.9.7's `borg setup` registers borg's Cortex hooks in Cortex's `hooks.json`, where Cortex reads them; older versions wrote them to a file Cortex never read. The normal upgrade's `borg setup` step does it, nothing extra.

### Launchd agents (install.sh)

`install.sh` is the only installer of borg's launchd agents: the resume watcher, the notification daemon, the usage watch, the reaper, the PR watch and the memory gate. `borg setup` installs none of them, and section 4 never runs `install.sh`, so a machine whose previous install predates 0.9.4 (when the resume watcher shipped), or that was upgraded by this page without ever running `install.sh`, has no resume watcher. `borg doctor` shows this as FAIL rows for `resume-watch` and `resume-probe`. `borg setup` also prints a warning naming any shipped agent that is not loaded, that warning is the other way to find it.

1. Ask the person, then run the installer from the borg-collective checkout once. Answer `N` to the plugin prompt, because the plugin is handled in section 4:

```
run-in <BORG> ./install.sh
```

2. Run `borg doctor`. Every RESUME row should now be OK except `resume-guardian`, which stays a known warning (section 6). On a machine signed in with a subscription this clears both the `resume-watch` and the `resume-probe` FAIL rows: the probe reads the path of the Claude binary from the watcher's plist, so it cannot pass without it. Tell the accounts apart by what `claude -p /usage` prints. A `Total cost:` summary is a usage-billed account: it has no session limit, so `resume-probe` shows `INFO`, not `OK`: limit-class resumes and the guardian's limit thresholds do not apply there, and every other resume path is unchanged. "You are currently using your subscription" with a limits breakdown and no `Current session:` line is a subscription with session limits, but the session percentage then has to come from the status line. Until `borg setup --statusline` is run and a session is open, `resume-probe` is a `FAIL` that names that command, and that FAIL is expected, not a probe bug. If the status line runs and Claude Code still sends it no `rate_limits` (an Enterprise seat can be like this), `resume-probe` shows `UNSUPPORTED`: the usage guardian cannot work on that account, nothing borg installs changes it, and doctor does not count it as a failure. Any other `FAIL` on that row means the probe could not read `/usage` at all: check `BORG_CLAUDE_BIN` in the watcher plist.

### Updating to 0.9.25: update order

0.9.25 needs no migration and no `borg setup` beyond the normal upgrade (section 4), because the recall Python loads from the borg-collective checkout that `borg` runs from. Two changes to the recall-miss retro loop: the Stop hook (`borg-recall-retro.sh`) no longer blocks the stop or orders a background retro; it prints one non-blocking note, once per miss, and `borg recall retro pending --briefs` is how you see the pending misses and their retro briefs when you choose. New in this change: when the checkout `borg` runs from is behind origin/main (a local-refs check, no fetch), the note and `retro pending` lead with one line saying how many commits behind, so pull before reviewing; and each retro brief now tells the worker to fetch, branch from a fresh origin/main, reproduce the miss there before any fix, and open no PR when it does not reproduce.

The hook change ships in the 0.9.25 plugin mirror and loads after a session restart. Check: `cat <BORG>/VERSION` prints 0.9.25, and `claude plugin list` shows borg-collective 0.9.25.

### Updating to 0.9.24: update order

0.9.24 needs no migration and changes no code. It gives 0.9.23 a new number so the plugin mirror can ship it: the mirror had already used 0.9.23 for a tests-only change (noah-goodrich/claude-plugins#99), and the version check refuses changed content under the same number. A machine on 0.9.23 follows the normal upgrade (section 4), then restarts every open Claude Code session so it loads the hooks and agents listed under 0.9.23.

Check: `cat <BORG>/VERSION` prints 0.9.24, and `claude plugin list` shows borg-collective 0.9.24.

### Updating to 0.9.23: update order

0.9.23 needs no migration. A machine on 0.9.22 follows the normal upgrade (section 4): `run-in <BORG> ./install.sh`, where `<BORG>` is your borg-collective checkout. An older machine does the earlier sections first, oldest first. Restart every open Claude Code session afterwards so it loads the new hooks and agents. The recall Python is loaded from the borg-collective checkout that the `borg` on PATH runs from, so fast-forward that checkout to 0.9.23. What changes for you:

- #719 (agent guard): the agent and workflow guards now allow the Cortex Code plugin's router agent, `snowflake-cortex-code:cortex-router-agent`, when the call names `sonnet` or `haiku`. A call with no model is denied, because the agent pins none and would inherit Opus. Install Cortex Code plugin 3.8.0 or later only after this release is loaded, and set its `router_model` option to `haiku` so its routing instruction passes the model.
- #717 (workers): `borg-nanoprobe`, `borg-grunt` and the recall retro brief forbid `git stash`, because every worktree of a repository shares one stash. Workers commit work in progress on their own branch instead.
- #698 (drone): `drone feature` and the nanoprobe worktree recipe fetch origin and start a new branch from its default branch, not from whatever the main checkout has checked out.
- #699 (resume): a drone window relaunched by the resume watcher gets the plain shell pane on the right, like a `drone up` window.
- #700, #701, #704 (canary): `config/canary-acks.tsv` records changelog lines already reviewed, so they no longer hold a Claude Code upgrade. `borg canary --gate-hash` prints a hash of the verdict inputs. A failed offline suite lists every failing test with its bats file.
- #702, #703 (canary): `borg canary fix` launches one unattended worker that fixes a failed canary on its own branch. A wrapper opens the PR, never merges it, and `borg next` shows a row asking you to review it.
- #710 (recall): `borg recall` now indexes and searches the calling session too, so a session can find its own work from before a compaction. Only its own `borg recall` calls are left out.
- #713 (recall): an unrelated query right after one that listed hits no longer counts as a rewording miss.
- #721 (recall): reading a saved `tool-results` or `memory` file, or a non-`.jsonl` file under a session directory, is no longer denied as a past transcript. A false-positive class with a retro in flight or an open PR starts no second worker.
- #705, #722 (tests): more script coverage, and the macOS contract check runs on `macos-26-intel`. Nothing changes at runtime.

The hook and agent changes (#698 for the nanoprobe, #717, #719) ship in the 0.9.24 plugin mirror and load after a session restart.

Check: `cat <BORG>/VERSION` prints 0.9.23. The plugin has no release with this content under 0.9.23; it goes from 0.9.22 to 0.9.24.

### Updating to 0.9.22: update order

0.9.22 needs no migration. A machine on 0.9.21 follows the normal upgrade (section 4): `run-in <BORG> ./install.sh`, where `<BORG>` is your borg-collective checkout. An older machine does the earlier sections first, oldest first. Restart every open Claude Code session afterwards so it loads the new hooks and skills. The recall Python is loaded from the borg-collective checkout that the `borg` on PATH runs from, so fast-forward that checkout to 0.9.22. What changes for you:

- #687 (recall R2d): adds the Stop hook `hooks/borg-recall-retro.sh`. When a session ends a turn with an unreviewed recall miss of its own, it has the session start a background retro nanoprobe (at most 2 per session).
- #694 (recall): a `started` retro with no `done` row counts as pending again after 24 hours, so its own session's hook can restart it, and `borg link` counts it too. The retro Stop hook now skips python3 when the session has no logged miss.
- #689 (recall): the `borg recall` CLI reads `CLAUDE_CODE_SESSION_ID`, the variable Claude Code exports, so its events and misses carry the real session id. Rows logged before 0.9.22 keep session `unknown`; they are not repaired.
- #686 (recall R2d): `borg link --brief` warns when the recall catalog is stale or empty (more than 20 unindexed archive files, an unindexed file over a day old, a last sync over 24 hours ago, or zero rows from a non-empty archive), and every warning names `borg recall rebuild`. `borg recall stats` prints a data review, and the briefing shows a review line 7 days after your first organic recall call until you run `borg recall reviewed`.
- #691 (scout): `hooks/scout-readonly-guard.sh` now lets `borg-scout` run read-only `borg recall <terms>`, `borg recall show <pointer>` and `borg spend --session <id>`. Every other recall verb (archive, purge, retro, rebuild, stats, reviewed, bench) and every other borg subcommand stays denied.
- #693 (borg-verify): in a repository with no `.devcontainer`, `/borg-verify` takes the PR's CI checks (`gh pr checks`) as its test evidence instead of trying `drone exec`, and the verdict says the tests ran in CI. It never runs tests on the host.
- #684 (doctor): `borg doctor` counts `last_ok_at` as guardian activity, so a usage guardian that parses every poll and never sweeps is no longer reported as dead.
- #685 (evals): the agent-gates eval fills `VERIFY WORKTREE` and `HEAD SHA` in the verifier prompt and stubs `drone`, which fixes V1 to V3 failing in the weekly sweep. Nothing changes at runtime.

The hook and skill changes (#687, #691, #693, #694) load after `claude plugin update` and a session restart.

Check: `cat <BORG>/VERSION` prints 0.9.22, and `borg link --brief` runs without a recall warning on a machine whose catalog is current.

### Updating to 0.9.21: update order

0.9.21 needs no migration. A machine on 0.9.20 follows the normal upgrade (section 4): `run-in <BORG> ./install.sh`, where `<BORG>` is your borg-collective checkout. An older machine does the earlier sections first, oldest first. Restart every open Claude Code session afterwards. The guard's Python body is loaded from the borg-collective checkout that the `borg` on PATH runs from, so if that checkout is not fast-forwarded to 0.9.21 the guard keeps the old behavior. What changes for you:

- The cold-return guard writes a fresh checkpoint before it holds a prompt (#682). Before 0.9.21, the hold message said `/clear` restores "the newest checkpoint (N h old)", which in a session that never compacted could be hours older than your last work. Now the guard first writes a checkpoint for this session through the same writer the PreCompact hook uses (its trigger is `cold-return`), and the message says `/clear` restores the checkpoint just written. If that write fails, the prompt is still held and the message falls back to the old age wording. A new file in `.borg/checkpoints/` that you did not ask for, right after a hold, is this checkpoint. It is only written in a directory where borg already lives.

Check: `cat <BORG>/VERSION` prints 0.9.21. After a hold (the first prompt after more than 60 minutes idle, in a session with over 120K tokens of context), the message reads `/clear restores the checkpoint just written`.

### Updating to 0.9.20: update order

0.9.20 needs no migration. A machine on 0.9.19 follows the normal upgrade (section 4): `run-in <BORG> ./install.sh`, where `<BORG>` is your borg-collective checkout (for example `run-in /Users/noah/dev/borg-collective ./install.sh`). An older machine does the earlier sections first, oldest first. Restart every open Claude Code and Cortex session afterwards so it loads the new hook and skill. What changes for you:

- The decision gate gains a card check (#672). When a turn writes a checkpoint, each `Waits on you` item that reads as a decision but is not a card is logged to `card-gate.jsonl` in the state root. `BORG_CARD_GATE` is `dry` (the default: log only, never block), `block` or `0`; `BORG_DECISION_GATE=0` turns off both checks. Leave it on `dry` for the measurement week: nothing is blocked until you set `block`.
- `borg checkpoint-prepare` prints a `CARRY_FORWARD` field (#673), and the borg-link-up skill rewrites each carried-forward one-line decision as a card.
- Past-session recall gains its catalog schema and sync (#666) and a deny hook (#665) that refuses a main session's manual reads of past transcripts and points it at `borg recall`.
- Past-session recall can now be searched (#669). `borg recall "<terms>"` returns at most 5 cards and 2 KB, ranked by relevance; narrow it with `--since`, `--until`, `--repo`, `--role user|assistant|tool`, and `--raw` prints the matching records unformatted. A single term that matches over 5% of rows is refused with a match count and the newest 5 hits. `borg recall show <pointer>` prints one record with the prompt before it and the reply after it (4 KB; `--context N` widens it). `borg recall rebuild` rebuilds the catalog from the transcript archive; a search against a missing or outdated catalog prints a fallback `rg` recipe and starts a rebuild itself. `borg recall stats` prints usage metrics (`--weeks N`). `borg recall bench` times the query paths on a copy of your catalog and prints each against its bound (`--scale N` repeats the rows).
- The recall deny hook is narrower and cheaper (#679). It no longer blocks a plain code search that merely mentions `.claude/projects`, and it no longer starts python on every tool call.
- Docs: one setup page, with the work-machine setup folded into this page (#663), and the R2 spec decisions (#664). Plans: six shipped directives assimilated (#671).

Check: `cat <BORG>/VERSION` prints 0.9.20, and after a session writes a checkpoint, `card-gate.jsonl` appears in the state root.

### Updating to 0.9.19: update order

0.9.19 needs no migration. A machine on 0.9.18 follows the normal upgrade (section 4); an older machine does the earlier sections first, oldest first. Restart every open Claude Code session afterwards so it loads the new hooks. What changes for you:

- The transcript archive now runs from hooks (#651, #652). `borg-transcript-archive.sh` runs at SessionStart, PreCompact and SessionEnd and hard-links every `~/.claude/projects` transcript into `transcripts/` under borg's state root, so Claude Code's own cleanup no longer deletes your past sessions. `borg recall archive` runs the same sweep by hand, and `borg recall archive --check` is the coverage canary: `borg link --brief` now prints a one-line warning when the archive is stale or a live transcript is not archived. `BORG_TRANSCRIPT_ARCHIVE=0` turns the sweep and the hooks off.
- `borg recall purge` exists (#653). `--session <id>` or `--project <dir>` removes that session's or project's archive copies (add `--dry-run` to list first), and `--all --yes` empties the archive. It never touches `~/.claude/projects`, and a purged session stays purged on later sweeps.
- The cold-return guard (#658). In Claude Code, the first prompt you send after more than 60 minutes idle in a session with over 120K tokens of context is held: the hook quotes your prompt back with the cost of re-reading the cold context, and sends nothing to the model. Send any prompt in that session again within 10 minutes and it goes through. `/` and `!` prompts and subagents are never held. `BORG_COLD_GUARD=0` turns the guard off. It is Claude Code only: Cortex sessions are never held.
- `borg spend` and the guard's cost line use the 5.x list prices (#660), so older cost figures from `borg spend` will differ from the new ones.

Check: `borg recall archive --check` prints nothing once a sweep has run.

### Updating to 0.9.18: update order

0.9.18 needs two steps beyond the normal upgrade (section 4): migrate each project's devcontainer and restart its container, then run `borg setup` once. A machine on 0.9.17 follows the normal upgrade and the list below; an older machine does the earlier sections first, oldest first. Restart every open Claude Code and Cortex session afterwards.

- Drone hardening (#634, #635, #637, #638). Each project's devcontainer must be migrated (migration PRs were opened 2026-12-09 in each project repository) and its container restarted with `drone restart <repository>` before the old `/host-home` mount is gone. Drone now stages `~/.claude.json` instead of mounting the whole home dir, mounts host config read-only, and `borg doctor` flags any read-write mount. SSH agent forwarding is now opt-in: `drone up <repository> --ssh`. `drone exec` reaches nanoprobe worktrees.
- `borg link --stacks --all` is now `--stacks --merged` (#633). `--all` means archived repositories only, the change #562 asked for. Update any script or alias that passed `--all` to see merged stacks.
- Run `borg setup` once after upgrading: it installs the repository's `borg-linkup-all` over the hand-installed copy (#618).
- `borg chores run` now starts a read-only Sonnet reviewer (#643): about $0.10 and 30 s on a nanoprobe's first push. `BORG_CHORES_REVIEW=0` turns it off.

Details of each entry that landed on main before this release:

- Nanoprobe and verifier instructions now run `make lint`, `pytest` and the eval bats through `drone exec <repository> --worktree <path>` instead of a host `.venv` in the worktree (#605). `tests/cli_contract.bats` and other macOS-premised tests stay on the host. No action needed.
- The chores gate now has a 4 second total deadline, under the hook's 5 second timeout (#598 item 10). When slow git runs past it the push is allowed and `chores-gate.jsonl` gets one `deadline-allowed` row, instead of the hook being killed. Python only: no action needed.
- `borg-linkup-all` is now shipped by the repo (#561). It used to be a hand-installed script in `~/.claude/bin`, and its message ended "then continue", so each drone resumed its task after the checkpoint. The repo copy (`bin/borg-linkup-all`) tells each session to write its link-up checkpoint and then stop. The next `borg setup` replaces the hand-installed copy, since setup copies every file in `bin/` over `~/.claude/bin`; that is the whole migration. Check: `grep -c 'then STOP' ~/.claude/bin/borg-linkup-all` prints 1 after `borg setup`.
- `borg chores run` now launches a separate read-only reviewer (#598 item 1). It runs `claude -p --model sonnet` with the Read, Grep and Glob tools only, reads the whole branch diff and the touched files in its own context, and prints at most 20 `path:line  finding` lines before the checklist; the nanoprobe sees only those lines. It is capped at 120 s, costs a few cents a run, and falls back to the old output with one line saying why on a timeout, a non-zero exit, unparseable output or a missing `claude`. `BORG_CHORES_REVIEW=0` skips it and prints exactly the old output. The ledger row gains `review` (ok, timeout, error, missing, off), `findings` and `cost_usd`. This is Python only: no plugin release and no migration. Check: `BORG_CHORES_REVIEW=0 borg chores run | tail -n 6` shows only the checklist, and the last row of `chores-ledger.jsonl` has `"review": "off"`.
- The plugin build now fails on drift (#521). `scripts/build-plugin.sh` exits 1 with a `DRIFT` error when the rebuilt mirror differs from its committed copy at an unchanged version; on a machine whose mirror is behind main that line is expected, and `borg setup` still finishes its other steps. Nothing for you to do.

### Updating to 0.9.17: update order

0.9.17 is a fix release on top of 0.9.16 with no migration. A machine on 0.9.16 follows the normal upgrade (section 4); a machine on 0.9.14 or 0.9.15 does the 0.9.16 section below first, then this one. Restart every open Claude Code and Cortex session afterwards so they load the rebuilt hooks.

- Safety guards enforce without `borg` on PATH (#611). The plugin build used to prepend `command -v borg || exit 0` to the eight guard hooks (bash, dispatch, workflow-model, agent-model, supabase, verifier, scout-readonly, nanoprobe), so a session whose PATH lacked `borg` ran with every guard silently off. The guards no longer carry that line; lifecycle and nudge hooks keep it. Run `claude plugin update`, then restart sessions. Check: `grep -c 'command -v borg' <PLUGINS>/borg-collective/hooks/bash-guard.sh` prints 0.
- `/borg-verify` (#617): the orchestrator creates and removes the verify worktree, not the verifier. Nothing for you to do.
- `borg doctor` (#616): a seat whose status line gets no `rate_limits` shows `UNSUPPORTED` on `resume-probe`, not a failure. Nothing for you to do.
- `break-glass` (#615) declines a global-class rule even when told it is confirmed. Nothing for you to do.
- `borg spend` (#614): the PR-counter wrapper list is frozen as a fixed set, `-u NAME` is skipped only after `env` or `sudo`, and rarer wrapped commands stay uncounted by design (`--cross-check` carries them). Plain `borg spend` output is otherwise unchanged.
- `borg next` (#613): a parked PR is treated as the human's to finish, not the agent's.
- The reaper judges detached worktrees by their own commit (#610), and usage parsing matches the limits-breakdown heading on its stable part (#608). Nothing for you to do.
- Tests (#612, #619): `pretooluse_failopen` runs without GNU timeout, and bats runs under bash 5 locally with a lint for non-final `[[ ]]`. Only a contributor sees this.
- Docs: a research note on Claude-native features against bespoke borg tooling (#586).

### Updating to 0.9.16: update order

0.9.16 covers 0.9.15 as well: the 0.9.15 tag (#606) shipped without a plugin mirror, so nobody installed it as a plugin, and 0.9.16 is the first mirrored release since 0.9.14. It is the first plugin build that carries the decision gate (#553) and the chores gate (#597). The 0.9.16 change itself is small: the SessionStart context skips directives that are finished and summarises past frontmatter (#607). Nothing for you to do for it.

The normal upgrade (section 4) is the required path from 0.9.14 or 0.9.15, with two extra steps: one repository-level step for the first item below, and `borg setup --statusline` again on a machine that already uses the borg status line (the status line item below). `borg setup` applies the output caps, the managed-rules changes and the Cortex hooks; everything else below arrives with the pull.

- `PROJECT_PLAN.md` is never tracked (#538). It is now a relative symlink to the in-flight directive under `docs/plans/directives/`, kept out of git by a `/PROJECT_PLAN.md` line in `.git/info/exclude`: editing the plan edits the directive, and `/borg-assimilate` archives the directive on the PR branch before the merge. `borg-plan`, the plan-promote hook and `borg start <slug>` create the link, and link-up and the SessionStart brief warn (they still read it as the plan) when a worktree still TRACKS one. borg-collective itself moved its tracked plan (the evals plan) to `docs/plans/directives/2026-10-30-evals-and-description-hillclimb.md`, so after you pull main the root `PROJECT_PLAN.md` file is gone from the checkout. To get the link back, run `borg start 2026-10-30-evals-and-description-hillclimb` in the borg-collective checkout (and in each worktree of it that should show the plan). If `git pull` refuses because the tracked `PROJECT_PLAN.md` has local edits (link-up flips, for example), those flips are already carried in the directive: discard them with `git checkout -- PROJECT_PLAN.md`, pull again, then run the `borg start` command above. For any other repository that tracks a `PROJECT_PLAN.md`, follow the hint on the `PLAN_TRACKED:` line of `borg checkpoint-prepare` (the SessionStart brief says the same): `git mv PROJECT_PLAN.md docs/plans/directives/<date>-<slug>.md`, commit, then `borg start <date>-<slug>`. When a directive already exists and the root file is a link to it, untrack only the root copy: `git rm --cached PROJECT_PLAN.md`, commit, then `borg start <date>-<slug>`. For a plan that already shipped, `git mv` it to `docs/plans/assimilated/` and run no `borg start`. A `docs/plans/PROJECT_PLAN.md` written by the old plan-promote hook still counts as an existing plan until you move it the same way. Check: `git ls-files --error-unmatch PROJECT_PLAN.md` fails and `git check-ignore PROJECT_PLAN.md` prints the path.
- Old branches still track `PROJECT_PLAN.md`. Git treats an ignored file as expendable, so checking out a branch from before #538 (one that still tracks `PROJECT_PLAN.md`) silently replaces the link with that branch's old file, and switching back deletes it without restoring the link. After you switch back, run `borg start <date>-<slug>` again in that checkout to re-link the in-flight directive. Check: `readlink PROJECT_PLAN.md` prints a `docs/plans/directives/` path.
- Status line (#543). If this machine uses the borg status line (you ran `borg setup --statusline` earlier), run `borg setup --statusline` again after the pull: plain `borg setup` never refreshes the copied `~/.claude/borg-statusline.sh`. The new copy also writes the session's rate-limit reading to `${XDG_STATE_HOME:-~/.local/state}/borg/rate-limits.json`, which the usage guardian reads when `/usage` prints no session line (`/usage` is now parsed by shape). `borg doctor` has a new `resume-guardian` warning, `usage guardian has never parsed a sample`. It is not the known benign one in section 6: it means the 85% sweep is blind, and the fix is `borg setup --statusline` with a session kept open. Check: `cmp <BORG>/bin/borg-statusline ~/.claude/borg-statusline.sh` prints nothing.
- Output caps (noah-goodrich/borg-collective#526). `borg setup` adds `BASH_MAX_OUTPUT_LENGTH=12000` and `CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS=8000` to the `.env` object of `~/.claude/settings.json`, each only when that key is absent. A value already there is never overwritten, and when `settings.json` is a symlink it writes through to the target. `borg setup` prints one `set <KEY>=<value>` line per key it added. Check: `jq '.env | {BASH_MAX_OUTPUT_LENGTH, CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS}' ~/.claude/settings.json`.
- The borg-managed rules (`~/.claude/borg-managed.md`) gain a scout rule (#526): a lookup expected to read more than about 3 files or 10k characters goes to a scout.
- Tidy before push. The commit reminder (`hooks/pre-commit-remind.sh`) now reaches every form of `git commit` and `git push`, including `git -C <path> commit`, and a nanoprobe is asked for a tidy pass and `borg chores run` instead of skills it cannot run. `agents/borg-nanoprobe.md` gains a "Tidy before push" step, and `borg chores run` is a new command (a stale-mention scan of the branch diff that appends to `chores-ledger.jsonl` in the state root and always exits 0). The normal upgrade (section 4) is enough; nothing to run by hand. Restart open Claude Code sessions so they load the changed hooks. A new PreToolUse hook, `hooks/borg-chores-gate.sh`, denies a nanoprobe's first `git push` or `gh pr create` once, in borg repositories only, unless `borg chores run` ran; the retry passes. Turn it off with `BORG_CHORES_GATE=0`, or log without denying with `BORG_CHORES_GATE=dry`. Check: `borg chores run` prints a checklist and exits 0. Both hooks import `borg_core` when they run, looking beside the script first, then at `BORG_ROOT`, then at the directory the `borg` on PATH resolves to. If none is found, or the `python3` on the hook's PATH is too old to import it (the stock macOS `/usr/bin/python3`, 3.9, was reported to fail), both hooks stay silent and allow everything, so a machine can look upgraded while the reminder and the stop do nothing. Check that the reminder is alive: `printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git -C /tmp commit -m x"},"agent_type":"borg-nanoprobe"}' | BORG_ROOT=<BORG> <PLUGINS>/borg-collective/hooks/pre-commit-remind.sh` prints a `CHORES REMINDER` line; no output at all means the hook went silent, so look at which `python3` and which `borg_core` it found. Leave out `BORG_ROOT=<BORG>` to test the path the hook really takes in a session. The gate writes one row per decision to `chores-gate.jsonl`, and `borg chores run` appends to `chores-ledger.jsonl`, both in borg's state root (`${XDG_STATE_HOME:-~/.local/state}/borg`).
- The decision gate (#553). A new Stop hook, `hooks/borg-decision-gate.sh`, blocks once per turn a final message that asks you to decide as a plain list (a label such as "Needs you" or "Decision needed" over a question or a "decide whether" sentence) when the turn made no AskUserQuestion call, and tells the agent to ask through AskUserQuestion instead. `/borg-link-up` now stores open decisions as cards in the checkpoint, and `/borg-link` asks them in rounds of 4. Turn it off with `BORG_DECISION_GATE=0`. It lets the turn end when it cannot read the transcript, and headless runs (`claude -p`, Agent SDK sessions) are exempt. Known and accepted (#596): a `?` on a `Chores:` line is read as a decision request and costs one blocked turn. It is registered for Cortex Code too; whether Cortex honors a Stop hook's block is unconfirmed. It arrives with the normal upgrade; restart open sessions to load it. Check: `ls <PLUGINS>/borg-collective/hooks/borg-decision-gate.sh` finds the file.
- The merge bar (#594). `/borg-verify` no longer runs a fix-and-retry loop: a FAIL goes to you as merge, park or close, and the skill has a "The merge bar" section. A review finding blocks a merge only when it was reproduced, is wrong behaviour and hits a usage that exists today; there is one verifier run and one review per head, and no automatic fix rounds. `borg pr gate --wait` now keeps an empty check list pending instead of reading it as green. Nothing for you to do.
- The borg-managed rules also gain a Decisions section (#572): a decision only you can make is asked through AskUserQuestion, one question per decision and up to 4 per call, with the recommended option first. `borg setup` writes it; restart open Claude Code sessions to load it. Check: `grep -n '^## Decisions' ~/.claude/borg-managed.md`.
- On a machine with Cortex Code, `borg setup` registers more of borg's hooks in Cortex's `hooks.json` (#518, #519): every hook the Claude plugin registers is now either registered for Cortex or listed as Claude-only, and the parity test enforces that. Cortex does not deliver SessionStart context to its model, so the checkpoint restore now arrives with your first prompt of a session instead, through a UserPromptSubmit hook (#522, `hooks/borg-cortex-restore.sh`). You see the restored context after the first prompt you type, once per session, and again after a compaction. Restart every open Cortex session, because a running session keeps the hooks it loaded.
- Eval sweep cap (#523). The weekly sweep, when you have opted in, now covers the `agent-gates` and `orchestrator-skills` evals. Its spending cap is $10 per sweep before 2026-11-03, $15 from 2026-11-03 up to but not including 2026-12-03, and $25 from 2026-12-03 on (Noah, 2026-11-25, replacing the automatic drop back to $10), each step by date with no human step (`borg_core/evals/sweep/core.py`, `sweep_cap_usd`). The 0.9.14 warning stands: a work machine does not set `BORG_EVAL_SWEEP=1`.
- `install.sh` message. When the eval sweep agent is already installed and `BORG_EVAL_SWEEP` is not set, it now says the agent was left alone and names the `=1` and `=0` switches, instead of saying it was not installed.
- `borg scan` skips `/private/var/folders` as a temporary root (#525), the spelling macOS resolves `/var/folders` to. An entry registered from there earlier stays until you run `borg rm <name>`.
- The automatic checkpoint written before a compaction now also works in Cortex, which keeps its messages in a `.history.jsonl` file beside the transcript (#519, `borg_core/checkpoint/precompact.py`). Nothing for you to do.
- `borg link` draws open stacks (#535). The Queen page and each directory's page now show the open stacks in up to 12 lines, then a `+N more open stacks` line. `borg link --stacks [<repository>]` draws every open stack, and `--stacks --all` adds the merged ones. Nothing for you to do. Check: `borg link --stacks`.
- `borg spend --session <id>` (#563, #582) reports one live session's cost from its transcripts, with `--since`, `--until`, `--json` and `--cross-check`. It counts agent transcripts at any depth, workflow agents included, and prints an `active hours` line. Plain `borg spend` is unchanged. Nothing for you to do.
- `borg-resume` no longer relaunches a session whose `claude` is still alive (#540). Registry rows gain `claude_start_epoch`, so a system timezone change no longer makes a live process look like a reused pid, and older rows are still read. Nothing for you to do.
- Branch housekeeping on GitHub (2026-12-03). The repository now deletes a pull request's branch when the PR merges (the setting "Automatically delete head branches" is on), and 40 already-merged branches were deleted from origin that day. No open-PR branch was deleted. On any other clone, run `git fetch --prune`, then `git branch -vv | grep ': gone]'` lists the local branches whose remote is gone; delete those after a look.
- Two branches the work machine pushed on 2026-12-02 are on origin on purpose, and neither is to be finished. If you are the session on the work machine, leave them as they are. `wip/cortex-cost-policy` (one commit, `618db2c7`) is reference only: the decision of 2026-11-25, recorded on issue #467 and confirmed on 2026-12-04, stands, so Cortex cost controls belong inside Snowflake and not in borg. Do not open a PR from it, do not rebase it, do not finish it. `wip/pre-review-gate` (one commit, `7fdf68bf`) was replaced by #597 ("Tidy before push", above). Do not finish or rebase it: its rewrite of `hooks/pre-commit-remind.sh` conflicts with main's. Main differs in two ways: the stop comes at the first push, not at the review request, and `borg chores run` being invoked satisfies it, which the hook observes, where the branch used a hand-made marker file; and it stops each agent once and never re-arms. The tree-keyed marker that branch shares with a team plugin was not adopted by borg; if that plugin still needs it, raise an issue instead of reviving the branch. Neither branch needs deleting now; their owner may delete them once nothing more is wanted from them.
- A cap on open agent PRs is decided but not built (#567). `docs/plans/directives/2026-11-28-wip-cap-then-tracker.md` records a cap of 5 open, non-draft agent PRs per repository. Nothing enforces it yet. Nothing for you to do.
- Plugin note. 0.9.15 got no mirror in the claude-plugins repository; the 0.9.16 mirror is the first since 0.9.14, so after `claude plugin update` the plugin reports 0.9.16 and carries every hook above. While main is ahead of the last mirrored release, `claude plugin list` still reports that release. `borg setup` rebuilds the local mirror from main on every run, which leaves modified files under `borg-collective/` in `<PLUGINS>`; that is why section 4, step a stashes them before the next pull. Skills, agents and hooks come from that local build, so section 6's check of the model-guard hook is the real parity test here, not the version string.

### Updating to 0.9.14: update order

0.9.14 retires three skills, slims the context borg loads, adds nudges that keep sessions small, lets a nanoprobe run a skill you grant it, and adds a weekly eval sweep that is off unless you turn it on. No migration is needed and the normal upgrade (section 4) is the whole required path.

The path from 0.9.13 or earlier, in order (the commands are in section 4):

1. Pull the checkouts (`git -C <BORG> pull --ff-only`, and the same for `<PLUGINS>`).
2. Run `./install.sh` or `borg setup`. A plain `./install.sh` does not install the eval sweep (see "Do not" below).
3. Check with `claude plugin list` that every plugin installed from the marketplace, not only borg-collective, shows its new version. A folder-sourced plugin is already updated by the pull (section 4, step c).
4. Restart every open Claude Code session and every open Cortex session.

What `borg setup` now does by itself, with nothing for you to run:

- It drops borg's dead Cortex skill registrations from `~/.snowflake/cortex/skills.json` on every run: `borg-search`, `borg-recon`, `fable-reviewer`, `no-unnecessary-read-perms`, `simplify`, and any borg skill path whose directory no longer exists. This replaces the old advice to remove retired skills from Cortex by hand. It also reports `cortex skill add` errors instead of hiding them.
- It updates the borg-managed rules (`~/.claude/borg-managed.md`), which gain a "Narrow reads" section and say to use Grep and Glob "where the session has them, otherwise grep/find through Bash". Claude Code leaves Grep and Glob out of main sessions on macOS, Linux and WSL by default, so a session without them is normal.
- It asks `git check-ignore` before appending `.borg/state.json` to a repository's `.gitignore`, so a repository that already ignores the file some other way is not touched.

Optional, only if you want them:

- `borg setup --statusline` makes the context nudge use the size of the context instead of a count of tool calls. Without it the nudge stays on the 75-call count. It copies `bin/borg-statusline` to `~/.claude/borg-statusline.sh` and sets `statusLine` in `~/.claude/settings.json` (through a symlink if the file is one), keeping every other key. The script also writes the session's context size to `${XDG_CACHE_HOME:-~/.cache}/borg/context/<session_id>.json`, which the nudge reads. What it does to an existing status line: a `statusLine` that is not borg's (its command does not end in `/borg-statusline.sh`) is refused. The command warns, prints the existing command, leaves the file untouched and exits 1. Only `borg setup --statusline --force` replaces it, and it keeps no backup, so copy the existing `statusLine` value out of `settings.json` first if you want it back. `borg setup --statusline=off` removes borg's own status line and script, and leaves a status line that is not borg's alone. A machine that already has its own status line should skip this step, or accept the 75-call nudge.
- `- Grant-skill:` lines let a nanoprobe run a named skill. A brief declares `- Skill: <name>`, and the Agent guard denies the spawn at the start unless the MACHINE-layer brief grants that name; nanoprobes answer `SKILL-NOT-GRANTED` or `SKILL-RAN`. Put one line per skill in `${XDG_CONFIG_HOME:-~/.config}/borg/extensions/agent-extensions/borg-nanoprobe/brief.md`, for example `- Grant-skill: simplify`. A repository-layer brief grants nothing. Grant only a skill whose whole flow stays inside the worktree: a skill that posts, merges or edits outside the worktree must not be granted. With no grant line, behavior is unchanged.

Do not:

- Do not set `BORG_EVAL_SWEEP=1` on a work machine. `BORG_EVAL_SWEEP=1 ./install.sh` installs the launchd agent `borg.eval-sweep`, which runs the live eval sweep every Sunday at 04:00 and spends money (a $10 sweep cap at 0.9.14; see "Updating to 0.9.16" for the current cap) on whatever account `claude` is logged into. It is for a personal machine only. A plain `./install.sh` leaves the agent alone, neither installing nor removing it, and `BORG_EVAL_SWEEP=0` removes it.

Changed behavior to know:

- Three skills are gone. `no-unnecessary-read-perms` is retired (its rule lives in your global `CLAUDE.md`), `borg-recon` is folded into `/borg-link` (ask it "what changed" or "catch me up"), and `fable-reviewer` is merged into `/borg-review` (say "apply the gates"). The plugin build drops the three directories. `break-glass` is slash-only: type `/break-glass`, because the model no longer sees it. Every skill description is now one quoted line, which Cortex needs to load a skill.
- `borg-researcher` runs on Haiku.
- `borg-scout` can run read-only Bash behind a guard, in Claude Code. The Cortex copy keeps no Bash.
- A PostToolUse hook nudges after a tool result over 8000 characters, to read narrowly.
- A PreCompact hook writes an automatic checkpoint before compaction, so a new file may appear in `.borg/checkpoints/` that you did not ask for. It carries the previous checkpoint's rows forward, so `borg next` and `borg link` still show what waits on you. It is only written in a directory where borg already lives.
- `borg handoff write|check` keeps one PR thread per worker handoff. The SessionStart context is smaller: no duplicate git block and a one-line vocabulary. `scripts/build-plugin.sh --help` prints usage and no longer builds.

For developers, the evals gained a JSONL run history (`python3 -m borg_core.evals.history --report`), tiers in the ledger, `evals/agent-gates` and `evals/orchestrator-skills`.

What `borg doctor` should show: the `eval-sweep` row is OK when the agent is not installed, which is the right state for a machine that never opted in. Section 6 lists the rest.

Known issue (noah-goodrich/borg-collective#510, not fixed): `/borg-review` in gates mode does not print its G1 to G5 ledger. Diagnostic mode is unaffected.

### Updating to 0.9.13: update order

0.9.13 trims the context borg loads and makes borg's agents work in Cortex Code. No migration is needed. What changes after the plugin update and a restart: `/borg-link-up`, `/borg-plan` and `/borg-collective-review` are much shorter and read their detail files from the skill's `references/` folder only when a step needs them (about 5k tokens less after every compaction); the nudge after 75 tool calls now says to link up and start a fresh session; and on a machine with Cortex Code, `borg setup` registers the plan-mode hooks and copies borg's six agents into `~/.snowflake/cortex/agents/` under the same names the skills use (`borg-collective:borg-scout`), registers the model guard on Cortex's `Agent` and `Task` calls, and warns when `CORTEX_THINKING_EFFORT` is `xhigh` or `max`, because Cortex runs every subagent at the session's effort and ignores each agent's own.

One behavior change on a machine that runs drones: `drone up` and `drone exec` now start the shared `dev-postgres` container only for a repository whose `.devcontainer/` names `dev-postgres`; every repository still gets the `devnet` network. A repository that reaches the shared database some other way, for example a connection string in a root `.env`, stops getting it started: add the name under `.devcontainer/`, or start it by hand with `docker compose -f <the file named by POSTGRES_COMPOSE in drone.zsh> up -d`. To list the repositories that mention it outside `.devcontainer/` (the ones at risk), run `grep -rl dev-postgres ~/dev --exclude-dir=.devcontainer --exclude-dir=borg-collective --exclude-dir=node_modules --exclude-dir=.git` and show the output.

The path from 0.9.12 or earlier, in order (the commands are in section 4):

0. Bring the dotfiles current (section 4, step 0). Skip it only if you already did it as part of this same upgrade.
1. Pull the checkouts.
2. Check with `claude plugin list` that borg-collective shows its new version. A folder-sourced plugin is already updated by the pull (section 4, step c).
3. Run `borg setup`.
4. Restart every open Claude Code session and every open Cortex session.
5. On a machine with Cortex Code, run `grep -l 'borg-collective:borg-' ~/.snowflake/cortex/agents/*.md` and show the output: six files named `borg-*.md`. If `borg setup` printed an effort warning, say so.

### Updating to 0.9.12: update order

0.9.12 is the one owned next list release: `borg next`, `borg link` and the arrival brief read each repository's newest checkpoint whole, and the items under a `Waits on you:` line in its Blockers section become the person's rows. No file migration is needed and `--json` only gains keys. One thing is not automatic: a checkpoint written before 0.9.12 has no `Waits on you:` line, and the reader drops a Blockers bullet that has no such lead-in, so what waits on the person shows nothing until a newer checkpoint is written in the new form.

The path from 0.9.11 or earlier, in order (the commands are in section 4):

1. Pull the checkouts.
2. Check with `claude plugin list` that borg-collective shows its new version. A folder-sourced plugin is already updated by the pull (section 4, step c).
3. Run `borg setup`.
4. Restart every open Claude Code session.
5. This step is the person's, and you cannot do it for them: a slash command runs inside the session it is typed in. Tell them to open the Queen session (`borg init`), run `/borg-link-up` there, and do the same in any repository session whose latest checkpoint has something waiting on them. Do not write a checkpoint yourself.
6. Once they say it is done, run this and show the output. It prints project names and owners only, no row text, so it is safe to send on:

```
borg next --rows --json \
  | jq '{rows: [.rows[] | {project, owner}], hidden}'
```

A good answer lists the Queen's waiting items with owner `YOU`. If the Queen has things waiting and none show, the newest Queen checkpoint still has the old wording: run `/borg-link-up` in the Queen session again and check that its Blockers section carries a line that reads exactly `Waits on you:`.

### Updating to 0.9.11: update order

0.9.11 is the arrival brief release: a new SessionStart hook prints a four-line brief when a session starts or resumes in a repository. No migration is needed: the new `focus.since.head_moves` key in `--json` is additive.

The path from 0.9.10, in order (the commands are in section 4):

1. Pull the checkouts.
2. Check with `claude plugin list` that borg-collective shows its new version. A folder-sourced plugin is already updated by the pull (section 4, step c).
3. Run `borg setup`.
4. Restart every open Claude Code session, because a new SessionStart hook ships through the plugin and a running session does not load it.
5. On the next start, look for "SessionStart:startup says:" followed by the brief.

### Updating to 0.9.10: update order

0.9.10 is the doorways release: the Queen page is one screen, `/borg-link` paints it verbatim, and `borg next --line` gives a one-line glance. No migration is needed: `--json` is unchanged and the new `card` field is additive.

The path from 0.9.9, in order (the commands are in section 4):

1. Pull the checkouts.
2. Run `borg setup`.
3. Check with `claude plugin list` that borg-collective shows its new version (a folder-sourced plugin is already updated by the pull, section 4, step c), then restart every open Claude Code session. The `/borg-link` and `/borg-next` skills changed, and a running session keeps the old ones.
4. Optional: run `borg setup --statusline` to show `borg next --line` in the Claude Code status line. `borg setup --statusline=off` removes it.
5. Optional: add the tmux `status-right` string from `docs/agents/commands.md` to your tmux config.

### Updating to 0.9.9: update order

0.9.9 is the contract step of the registry key rename (below): the registry file uses only `repositories`, and the old `projects` key is no longer read. The order of the upgrade matters on a machine whose registry still has the old key.

The path from 0.9.8, in order (the commands are in section 4):

1. Pull both checkouts.
2. Update every plugin installed from the marketplace, borg-collective and any other (a mirror release can bump several at once).
3. Run `borg setup` right away. It renames the key and writes a timestamped backup first.
4. Restart every open Claude Code session.
5. Run `borg doctor` and compare it with the rows below.

Until setup has migrated the file, hooks and the notify daemon read the unmigrated file as empty, and every other borg and drone command refuses it with a pointer to the fix. `borg doctor` shows a FAIL row named `registry-key`. A machine that already migrated the registry in 0.9.8 has nothing extra to do for this; its `registry-key` row is OK from the start.

What changes for a session after the restart: the plugin ships one fewer borg skill, several borg skill descriptions are shorter, and the research plugin keeps a single front door, `/research`. A running session keeps the skills it loaded until it restarts.

What `borg doctor` should show after 0.9.9:

- `registry-key` is OK and names `repositories`.
- `resume-probe` is OK on a subscription account. On a usage-billed account (one whose `/usage` prints a `Total cost:` summary, not session limits) it is INFO, "usage-billed account", not FAIL. On a subscription whose `/usage` is the limits breakdown with no session line, it is a FAIL that names `borg setup --statusline` until that status line is installed and a session is open, and `UNSUPPORTED` (not a failure) when the status line runs and Claude Code sends no `rate_limits`. Any other FAIL on that row means `/usage` could not be read at all.
- `resume-watch` and `resume-log` are OK once `install.sh` has loaded the launchd agents (see "Launchd agents" above). `resume-log` can be WARN ("no watcher pass recorded yet") for the first minute after an install; run doctor again.
- `resume-guardian` is WARN and stays so. It says the usage guardian looks dead and that this is a warning only, because borg-resume runs its own probe.
- `resume-switch` is INFO, "off (injection allowed)", unless you paused resume on purpose.
- Any other WARN or FAIL row is worth reading.

Checks that the new behaviour works, with `borg link --overview` on a machine that has `gh` signed in:

- The GitHub track runs: it is not skipped, and the SIGNALS section has no line starting `sweep: adapter 'github'`. Rows under WAITING ON YOU carry their PR number as a link in terminals that render links.
- If the sweep still fails, that SIGNALS line now carries gh's own error text and names the repositories the failed request covered, where 0.9.8 only said it failed. Partial results are kept, so one slow request no longer blanks the rest. Fix what gh names (sign in with `gh auth login`, or wait out a rate limit).
- For a large registry, three knobs tune the sweep, set in the shell profile: `BORG_RECON_GITHUB_CHUNK` (repositories per request, default 5, at most 50), `BORG_RECON_GITHUB_JOBS` (requests in flight, default 8, at most 16) and `BORG_RECON_GITHUB_TIMEOUT` (seconds per request, default 6, at most 60). If requests time out, lower the chunk size first. `borg link` gives the whole sweep 10 seconds, so raising the timeout alone does not help there.
- The Queen session's startup roster folds repositories idle for more than 7 days into one count line. `BORG_QUEEN_IDLE_DAYS` changes the cutoff; a non-numeric value falls back to 7. The full list is always `borg link`.

Leftovers from earlier upgrades, each safe to repeat. `borg scan` skips temporary directories now, but an entry registered earlier stays: remove it with `borg rm <name>`. `borg reap` lists registry entries whose directory no longer exists, and `borg reap --drop-missing` removes exactly those entries from the registry and touches nothing on disk. `borg reap` also downgrades sessions with no live process to idle, which is what clears stale "waiting" rows.

### Registry key (`projects` to `repositories`)

The registry file (`~/.config/borg/registry.json`, or under `XDG_CONFIG_HOME`) keeps its repositories under a top-level key. The key moved from `projects` to `repositories` in three steps. Step one, in 0.9.6, made every reader accept both. Step two, in 0.9.8 as noah-goodrich/borg-collective#420, made every writer keep whichever key the file already has. Step three, in 0.9.9, drops the old key: from that release on, the old `projects` key is no longer read, and a new registry file is created with `repositories`.

The normal upgrade handles it. Section 4 runs `borg setup`, and `borg setup` renames the key for you. It is safe to repeat: when the file already has `repositories` it does nothing, and when it renames it writes a timestamped backup next to the file first (`registry.json.bak.<UTC stamp>`).

A registry file that still has only `projects` is never read as an empty registry and never overwritten. Every borg command that reads the registry stops with a message that starts "borg: registry file (<path>) still uses the retired 'projects' key, which is no longer read", names `borg setup` and `python3 -m borg_core.registry.cli migrate-key` as the fix, and changes nothing.

`borg doctor` shows the same condition as a FAIL row named `registry-key`. The python tools print the same sentence as an error. If you see it, rename the key by hand with the steps below. If you ran `borg setup` as part of the upgrade you will not see it.

1. Preview the change. It prints one line and writes nothing:

```
python3 -m borg_core.registry.cli migrate-key --dry-run
```

   Run it from the borg-collective checkout (`run-in <BORG> ...` or `cd` there first). "nothing to do" or "already uses 'repositories'" means the file is already migrated; skip to step 3.

2. Run it for real. It writes a timestamped backup next to the file first:

```
python3 -m borg_core.registry.cli migrate-key
```

3. Confirm the board still lists every repository and that doctor is clean:

```
borg link --overview
borg doctor
```

   If the board comes back empty, restore the backup it named (copy it over `registry.json`) and report; nothing else was changed.

### From 0.9.5 or earlier to 0.9.6: stack manifests

Since 0.9.6, borg reads stack manifests only from `<repository>/.stacks/`. A repository that still keeps them under `.borg/chains/` or `.borg/programs/` is no longer read. If you skip this step, that repository's stacks disappear from `borg link` (it prints a warning naming the repository instead) and stack commands see nothing there.

1. See which repositories are affected. `--overview` forces the cross-repository page from any directory:

```
borg link --overview
```

   Each affected repository is named in a warning that mentions `borg stack migrate`. If none is named, this migration is done. A registered path that is a subdirectory of a repository, not its top level, is skipped by `borg stack migrate`, by name ("not a git repository (or not the top level of one)"), and stays named by `borg link --overview` afterwards. This is the usual reason a machine still shows unmigrated manifests after running the migration. Fix it by registering the repository root and removing the subdirectory entry: `borg add <REPOSITORY-ROOT>`, then `borg rm <SUBDIRECTORY-NAME>` (names come from `borg link --overview`), then migrate and commit at the root.
2. For each named repository: if there is uncommitted work under its old `.borg/chains/` or `.borg/programs/` folder, commit or clean it first, because migrate skips a repository with uncommitted changes there. Ask the person if unsure.

3. Preview, then migrate. `<REPOSITORY>` is a registered name or a directory. Migrate moves the manifests into `.stacks/` and stages the move; it never commits.

```
borg stack migrate --dry-run <REPOSITORY>
borg stack migrate <REPOSITORY>
git -C <REPOSITORY> status --short
```

4. Review the status output, then ask the person and commit the move in that repository, for example with the message `chore: move stack manifests to .stacks/`.

5. If the repository's default branch already carries the migrated file, merge the default branch instead and delete the old copy.

6. Run `borg link --overview` again. The warning should be gone for each migrated repository. If the page still names a repository, re-read step 1: the entry is most likely a subdirectory registration, and migrate will not touch it until that is fixed.

## 6. Verify

Show the person the output of `borg version`, `claude plugin list | grep borg-collective` and `borg doctor`, all three, whether or not they pass.

- `borg version` prints the release you expect. The expected release is the content of the `VERSION` file in `<BORG>`.
- `borg doctor` is green. One warning is known and benign: a `resume-guardian` row that reads `usage guardian last active ...` (or `no usage-guardian.json`) is marked `WARN` and says it is a warning only, because borg-resume runs its own usage probe. On a usage-billed account (`/usage` prints `Total cost:`) `resume-probe` reads `INFO`, and on an account where Claude Code sends no `rate_limits` it reads `UNSUPPORTED`; both are correct. Any other `WARN` or `FAIL` row is worth reading. A `gh` row below the version floor means upgrading `gh`. The full list of rows to expect after 0.9.9 is in section 5.
- `borg link --overview` renders a page, with no unmigrated-manifest warnings and no `sweep: adapter 'github'` line under SIGNALS.
- In a Claude Code session started after the update, or from a shell with `claude plugin list`, the `borg-collective` plugin shows the same version as `borg version`. The version string alone is not proof: the committed mirror can lag source. Also check that the installed plugin ships the model guard: `ls <the Read from: directory of the borg-collective entry>/hooks/borg-agent-model-guard.sh` must find the file. While main is ahead of the last release, `claude plugin list` reports the release version (see "Updating to 0.9.16").
- The dotfiles checkout is current: `git -C <DOTFILES> status --short --branch` shows `main` with no `behind`. On a machine with Cortex, `readlink ~/.snowflake/cortex/RULES.md` points into `<DOTFILES>/cortex/RULES.md`.
- tmux carries the hyperlink setting: `tmux show-options -s | grep hyperlinks` prints a line. A tmux server that was already running needs the re-attach in section 4, step 0.

## 7. Rollback

Rolling back is rare. The steps below return a machine to 0.9.5.

1. Check out the previous tag in the borg checkout and refresh what borg installs:

```
git -C <BORG> checkout v0.9.5
borg setup
```

2. Check out the matching commit of the plugin mirror. The plugin loads from that folder, so the checkout is the rollback and `claude plugin update` has nothing to do (section 4, step c). The first command lists the mirror's version bumps, newest first; pick the commit whose subject says 0.9.5. The last command should show borg-collective at 0.9.5.

```
git -C <PLUGINS> log --oneline -5 \
  -- borg-collective/.claude-plugin/plugin.json
git -C <PLUGINS> checkout <COMMIT> -- borg-collective
claude plugin list
```

3. Restart open Claude Code sessions.

Version 0.9.5 reads stack manifests only from the old root. A rollback after the stack migration needs the migrated files moved back by hand: for each repository, move the files from `.stacks/` to `.borg/chains/` with `git mv`.

To return to the current release afterwards: `git -C <BORG> checkout main`, then section 4.

## 8. Troubleshooting

- The pull refuses because of modified mirror files. Those are generated files from an earlier local build. Stash them (section 4, step a) and pull again. Do not discard them.
- `claude plugin update` says "read from its folder ... nothing to update". That is expected for a local-folder marketplace: the plugin loads straight from the checkout, so the pull in section 4, step b is the update, and it takes effect at the next session start or `/reload-plugins`. If `claude plugin list` still shows the old version, the checkout was not pulled: pull `<PLUGINS>` and restart. For a marketplace served from GitHub, run `claude plugin marketplace update <MARKETPLACE>` first, then the update.
- borg says `unknown command` after the pull. `PATH` points at a different checkout than the one you pulled. Run `command -v borg | xargs readlink -f`, then either pull that checkout or run `./install.sh` from the intended checkout, which re-points the `borg` link (ask first on a machine that already has borg).
- Hooks and skills still look old. The Claude Code session was started before the update. Restart it.
- A plugin other than borg-collective is still on its old version, or a skill that was removed still appears. Only the plugins you updated by name were updated. Run `claude plugin list`, update every `<name>@<MARKETPLACE>` entry (section 4, step c), and restart.
- The dotfiles pull refuses. A file in `<DOTFILES>` is modified; the usual one is `tmux/tmux.conf`, edited in place by an older `borg setup`. Stash it by name (section 4, step 0) and pull again.
- The dotfiles installer typed `source ~/.zshrc` into a Claude Code or Cortex pane. That is what it does to every tmux pane. The line is harmless, and the person should run the installer from a plain terminal next time.
- Links in a Claude Code or Cortex session are still not clickable after the update. The tmux server has not re-read its config for the attached client. If `tmux show-options -s | grep hyperlinks` prints nothing, run `tmux source-file ~/.config/tmux/tmux.conf`; then detach and attach again.
- The dotfiles installer aborts on a fresh machine at the settings merge, or prints a jq error naming `claude/code/settings.json`. The dotfiles checkout predates noah-goodrich/dotfiles#31. Run `git -C <DOTFILES> pull --ff-only` and run the installer again.
