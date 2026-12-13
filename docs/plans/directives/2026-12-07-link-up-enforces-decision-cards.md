# Directive: Link-up enforces the decision-card format

*Filed: 2026-12-07 · Status: Accepted 2026-12-13, built in #672 and #673*

**tl;dr** — `/borg-link` can ask a waiting decision only when its checkpoint wrote it as a card, and on 2026-12-07 not one of 41 waiting rows was a card, so it had nothing to ask. Teach the decision gate's Stop hook to judge the checkpoint a turn just wrote, log one-line decisions for a dry week, have `checkpoint-prepare` hand the carried-forward ones back for rewriting, then block once per turn.

> **Filing approved by Noah 2026-12-07.** Noah accepted the design on 2026-12-13.

## Problem

- **The parser only makes a card from sub-bullets.** `_wait_entry` in `borg_core/recon/core.py` (lines 360-385) attaches `decision_card` only to an item with indented sub-bullets, one of them `Why open:`, `Options:` or `Recommend:`. A one-liner, even a wrapped one, stays plain text.
- **No waiting row carries a card.** Measured twice on 2026-12-07 with `borg next --rows --json --all`: 0 of 61 YOU rows in the morning, 0 of 41 across 14 repositories at filing.
- **17 of those 41 are decisions.** Run as `Waits on you: <text>` through the decision gate's own detector (`asks_for_decision` in `borg_core/decisiongate/core.py`), 17 count as decision requests. The other 24 are chores and go-aheads ("merge #N") the detector leaves alone.
- **Nothing checks the writer.** `skills/borg-link-up/references/decision-card.md` says how to write a card. No hook, verb or test looks at what a session wrote.

**Correction to the brief.** Most of the 41 predate the instruction. The card format arrived in #553 (2026-12-04), and `VERSION` has read 0.9.14 since #515 (2026-11-02), so the installed 0.9.14 cache has no `references/decision-card.md`. The local plugin source that skills load from gained it at 08:23 on 2026-12-07, an uncommitted build, after the 07:51 sweep had written most of the board's checkpoints. Since 08:23 one session followed it in part: its checkpoint holds 8 waits, 2 of them cards and 3 one-line decisions by the detector. A card written sometimes and skipped sometimes is the case a check exists for, and text alone has failed here before: 0 of 116 nanoprobes tidied under the chores reminder, and the decision gate exists because memory rules failed twice. The correction changes the order: measure in dry mode on a released plugin before blocking anything.

## Solution

**One detector, one hook.** `hooks/borg-decision-gate.sh` already reads the turn from the transcript, owns the detector, blocks at most once per turn, fails open and opts out with `BORG_DECISION_GATE=0`. It gains a second check:

- **What it reads.** Each file under `.borg/checkpoints/` that a Write or Edit call in this turn touched, read whole after the call.
- **What it flags.** Each `Waits on you` item from `recon.core.checkpoint_owned_items` (the parser the board uses) that has no `decision_card` and that `asks_for_decision` calls a decision when written as `Waits on you: <text>`.
- **Switch.** `BORG_CARD_GATE` takes `dry` (the default at first), `block` or `0`. `BORG_DECISION_GATE=0` turns off both checks.

Rolled out by the repo's expand, migrate, contract rule:

1. **Expand: dry.** Each flagged item appends one row (repository, checkpoint, title) to `card-gate.jsonl` in the state root, rotated by `rotate_log`. Nothing blocks. A Stop hook's stderr reaches no one (`2026-10-04-stop-hook-warnings-are-invisible.md`), so the ledger is the output.
2. **Migrate: through the next link-up.** The check judges only what a turn writes, so no stored checkpoint fails it and none is rewritten by hand. `borg checkpoint-prepare` gains a field listing the previous checkpoint's one-line decisions, and the link-up skill tells the session to carry each one forward as a card. Each repository converts at its next link-up.
3. **Contract: block once.** After the dry week, the default flips to `block`: `{"decision": "block", "reason": ...}` naming each flagged title and `references/decision-card.md`. It shares the decision gate's per-turn marker, so a turn is blocked at most once by either check, and the retry always passes.

## Non-Goals

- No parser change. One-liners and cards parse as they do today, and a chore stays one line.
- Card quality goes unchecked. A card with a thin `Options:` passes; only a missing card is flagged.
- Recall is not chased. A go-ahead the detector does not flag ("say yes before the force-push") stays a one-liner.
- Old checkpoints are not rewritten. History stays as written.
- Not the plugin release. Both the card instruction and this check reach sessions only in a release past 0.9.14, and that call is Noah's.

## Alternatives Considered

- **The check inside `checkpoint-prepare`.** No as the gate: prepare runs before the session writes, so it sees only the previous checkpoint. Kept for step 2, where the previous checkpoint is the point.
- **A new PostToolUse hook on Write.** Rejected: it would flag a few seconds sooner, but needs its own plugin registration, Cortex parity entry, transcript reader and once-per-turn marker, all of which the decision gate already has.
- **Stronger wording in the skill alone.** Rejected by evidence: 0 of 116 under the chores reminder, and two failed memory rules before the decision gate.
- **Block from day one.** Rejected: there is no baseline for how often a session that has `decision-card.md` still writes one-liners. A dry week measures it at no cost.
- **Let the parser promote a one-line question to a card.** No. A card is worth asking because it carries Context, Options and Recommend; a promoted one-liner would put a bare question to Noah with no context, the failure the format exists to stop.

## Acceptance criteria

- [x] **AC1:** in dry mode, a turn that writes a checkpoint with a one-line decision under `Waits on you` appends one ledger row per item and never blocks.
- [x] **AC2:** a card, a chore, `Waits on you: none`, an auto-checkpoint and a checkpoint the turn did not write produce no row and no block.
- [x] **AC3:** in block mode, the turn is blocked once with every flagged title in the reason, and the retry passes unchanged.
- [x] **AC4:** at most one block per turn across the final-message check and the checkpoint check.
- [x] **AC5:** `checkpoint-prepare` lists the previous checkpoint's one-line decisions, and the link-up skill says to rewrite them as cards.
- [x] **AC6:** every internal error lets the turn end; `BORG_CARD_GATE=0` and `BORG_DECISION_GATE=0` each turn the check off.

## How we will know

- **Dry week**, starting at the 0.9.20 release, the first that ships `decision-card.md` and the check: the share of written checkpoints with a flagged item, from the ledger. That number decides whether step 3 is needed. #674 (dedupe dry-mode ledger rows) must land before the week's numbers are read, or repeat rows inflate the share.
- **After the flip:** YOU rows with a `decision_card` against YOU rows the detector calls decisions. Baseline 0 of 17; target 17 of 17, with any miss a ledger row.
