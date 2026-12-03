---
name: borg-review
description: "Mid-session diagnostic and start-of-change gates. Checks progress against the plan, detects scope creep and bad loops, and gives you ONE recommendation. Use when stuck, scattered, unsure you're building the right thing, starting a non-trivial change, or to \"apply the gates\" or \"fable mode\"."
user-invocable: true
---

# Borg Review — Mid-Session Diagnostic

Do the analysis yourself — read the plan, check the code, run git commands, and TELL the developer
what you found. Don't ask them to self-assess. They called this because they've lost the thread.

## Local Extensions: 01-context

Before loading context, check for local extension files. Read each file below that exists, in order; later files
extend or override earlier ones.

1. `~/.config/borg/extensions/skill-extensions/borg-review/01-context.md` (per machine)
2. `<repository root>/.borg/skill-extensions/borg-review/01-context.md` (per repository)

**Precedence has one exception, and it inverts the order:** a file declaring `- Prefer-tool:`
asserts something about THIS MACHINE, so when both layers declare it the MACHINE layer wins.
Everything else is repository policy and the repository layer wins. Full rules: `docs/extensions.md`.

If neither exists, skip silently — do not mention extensions, do not warn, do not change behavior.


## Start-of-change gates

When a non-trivial change is about to start, or the user says "apply the gates" or "fable mode", this is not a mid-session diagnostic: Read `references/gates.md` (relative to this skill's base directory) and run its five gates (scope, evidence, adversarial self-review, real test runs, calibrated replies), emitting the ledger before the first edit. Otherwise skip this section and go on to Step 1.

## Step 1: Load Context (silently)

1. Find the plan with `borg checkpoint-prepare --plan-path --cwd <repository root>` (it prints the plan's path or nothing, and a worktree has no `PROJECT_PLAN.md` link of its own) and read that file if it printed one; never open `<repository root>/PROJECT_PLAN.md` directly
2. Run `git diff --stat` and `git log --oneline -5`
3. Check uncommitted changes
4. Review what files were touched in this conversation

If there is no plan (the command printed nothing): lead with that and ask if they want to run `/borg-plan` first.

## Step 2: Present the Diagnostic

```
Session diagnostic:
  Plan: [exists / missing]
  Progress: [N] of [M] criteria addressed

  ✓ [Criterion met — with evidence]
  ◐ [Criterion partially done — what remains]
  ✗ [Criterion not started]

  Assessment: [on track / drifting / stuck]
```

## Step 3: Flag Problems

Name any you find. Be direct.

**Scope creep:** Work that doesn't map to any criterion → "This is scope creep. Recommend: stop
and refocus / note for later / add to plan with timeline adjustment."

**Loop detection:**
- Same error 3+ times → "Current approach isn't working. Try [option A] or [option B]."
- Undo-redo → "We've changed and reverted [thing]. What specifically was wrong with version 1?"
- Yak-shaving (3+ levels deep) → "We're [N] levels from the original task. Shortcut: [simpler path]."
- Perfectionism → "This already meets the criteria. Ship it."

**Verification gaps:** "We completed [criterion] but haven't verified it. Run: [command]."

**Energy drop** (shorter messages, repeated questions): "Momentum is dropping. Take a break or
timebox: 15 more minutes, then ship what we have."

## Local Extensions: 02-output

Before settling on the single recommendation, check for local extension files. Read each file below that exists, in
order; later files extend or override earlier ones.

1. `~/.config/borg/extensions/skill-extensions/borg-review/02-output.md` (per machine)
2. `<repository root>/.borg/skill-extensions/borg-review/02-output.md` (per repository)

**Precedence has one exception, and it inverts the order:** a file declaring `- Prefer-tool:`
asserts something about THIS MACHINE, so when both layers declare it the MACHINE layer wins.
Everything else is repository policy and the repository layer wins. Full rules: `docs/extensions.md`.

If neither exists, skip silently — do not mention extensions, do not warn, do not change behavior.

Fold any extension instructions into the recommendation. **There is deliberately no
`03-followup` for this skill.** Its entire contract is that it ends on exactly ONE action, and a
hook that runs after the recommendation invites a second — which is the failure mode the
one-recommendation rule exists to prevent. If a machine needs post-review behaviour, it belongs in
the skill the recommendation points at.

## Step 4: One Recommendation

End with exactly ONE action. Not options. One thing.

- On track → "Next: [specific criterion]."
- Scope crept → "Park [tangent]. Back to [criterion]."
- Stuck in loop → "Stop. Try [specific alternative] instead."
- Blocked → "Switch repositories. Come back when [blocker] resolves."
- Done → "All criteria met. Run `/borg-assimilate`."
- Fading → "Good stopping point. Run `/borg-link-up`, then break."

Can't pick one? Pick the one that ships something soonest.

## Optional: The Collective Review

If the diagnostic reveals significant concerns (multiple criteria unmet, scope creep detected, or
stuck in a loop), run The Collective Review from `borg-collective-review` to get structured
multi-perspective analysis before making your recommendation. This adds depth when the simple
diagnostic isn't enough.
