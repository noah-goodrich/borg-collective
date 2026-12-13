# decisiongate rules

The Stop hook `hooks/borg-decision-gate.sh` is a thin wrapper over this package (pure detector `core.py`, transcript reader `hook.py`). Full note: `docs/agents/decision-cards.md`.
The card check (`BORG_CARD_GATE`, dry by default) lives in the same hook: `core.card_gaps` judges, `hook._flagged` reads the checkpoints a turn wrote.
