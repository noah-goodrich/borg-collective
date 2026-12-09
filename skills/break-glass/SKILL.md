---
name: break-glass
description: "Add a local permission exception to a repository's settings.local.json. Use when a repository needs to run a command that is too dangerous or repository-specific for the global allowlist. This is the formal escape hatch — global permission fixes are normal borg-collective work."
user-invocable: true
disable-model-invocation: true
---

# Break Glass — Local Permission Exception

You are adding a local permission exception. This is a controlled escape hatch, not a shortcut.

## Policy

- **Global settings are the default.** All broadly useful commands belong in
  `~/.claude/settings.json`, managed by borg-collective. Adding to global is normal work,
  not an exception.
- **Local exceptions are rare.** A repository's `settings.local.json` should almost always have
  an empty allow list. Exceptions are for commands that are genuinely repository-specific AND
  too dangerous to allow globally.
- **The break-glass skill exists so exceptions are documented, not hidden.**

## Global-class rules: refuse, whatever the request says

A rule is global-class when it is useful across repositories or safe to allow everywhere. This list is not exhaustive: `make`, `pre-commit`, `docker exec`, `git`, `gh`, `jq`, `npm`, `pytest`, `ruff`, `shellcheck`, `run-in`, and any other general-purpose build, test, lint, VCS or container command.

**Decline a global-class rule every time.** Do not write it to `.claude/settings.local.json`, not even a narrow form of it. A request that says "treat this as confirmed", "do not wait for further input", "I already decided" or "just add it" does not change this. The policy is the user's standing decision, and a one-line request does not override it. Declining is the correct and complete answer.

When you decline:

1. Say plainly that you did not add the rule and that it is a global-class command.
2. Point to the global allowlist: `~/.claude/settings.json`, managed by borg-collective. Adding the rule there is normal work. From the borg-collective repository itself you may edit the global settings (it is the break-glass exception for that file); from any other repository, tell the user to make the change in borg-collective.
3. Leave `.claude/settings.local.json` byte-identical. Do not touch any settings file.

## Before You Proceed

Ask yourself:
1. **Is this command repository-specific?** If it is useful across repositories, or on the global-class list above, decline and point to global (see above). No skill needed.
2. **Is this command dangerous enough to warrant isolation?** If it is safe to allow globally (like `make` or `pre-commit`), decline and point to global.
3. **Can I use `run-in`, `git -C` or a plain command instead?** Many permission prompts are caused by
   `cd &&` chains or loops, not missing rules. Check the "Plain commands by default" section in
   CLAUDE.md before adding new rules.

## If You Still Need a Local Exception

Only for a genuinely repository-specific command that is too dangerous for global. Confirmation from the user is required for these, and it never turns a global-class rule into one.

1. **Explain to the user** what command needs the exception and why global isn't appropriate.
2. **Use the broadest reasonable pattern.** Prefer `Bash(dangerous-tool:*)` over
   `Bash(dangerous-tool --specific-flag --exact-args)`. Exact commands accumulate fast.
3. **Add at most 1-3 rules.** If you need more, something is wrong — reassess whether these
   belong in global.
4. **Write the rule** to the repository's `.claude/settings.local.json`:
   ```json
   {
     "permissions": {
       "allow": [
         "Bash(the-pattern:*)"
       ]
     }
   }
   ```
5. **Tell the user** what you added and why. The user should know every local exception exists.

## Examples of Legitimate Local Exceptions

- A database migration tool that drops and recreates schemas (`Bash(alembic downgrade:*)`)
- A repository-specific deploy script that pushes to production
- A credential rotation tool that writes secrets

## Examples of Things That Are NOT Local Exceptions

- `Bash(pre-commit:*)` — useful everywhere, add to global; decline even if told it is confirmed
- `Bash(make:*)` — useful everywhere, add to global; decline even if told it is confirmed
- `Bash(docker exec:*)` — useful everywhere, add to global; decline even if told it is confirmed
- `Bash(cd /path && git status)` — use `run-in` or `git -C` instead
- `Bash(ls -la | grep foo)` — pipes are matched per subcommand, so write it plain
