"""The decision-card reference's fenced example must stay readable in a terminal (72 columns) and still parse."""

import re
from pathlib import Path

from borg_core.recon import core as recon

DOC = Path(__file__).resolve().parents[2] / "skills" / "borg-link-up" / "references" / "decision-card.md"


def _example() -> list[str]:
    found = re.search(r"```markdown\n(.*?)\n```", DOC.read_text(encoding="utf-8"), re.DOTALL)
    assert found, "the reference holds no fenced markdown example"
    return found.group(1).splitlines()


def test_every_fenced_line_fits_in_72_columns():
    assert [line for line in _example() if len(line) > 72] == []


def test_the_example_parses_as_a_decision_card_and_a_chore():
    checkpoint = "## 4. Blockers\n\n" + "\n".join(_example()) + "\n\n## 5. Next Session\n- Next.\n"
    items = [item for item in recon.checkpoint_owned_items(checkpoint) if item["owner"] == "YOU"]
    assert len(items) == 2
    card, chore = items
    assert card["text"].startswith("Close or restate #97?")
    assert "\n" not in card["text"]
    for needle in ("Context:", "Why open:", "Options:", "Pro:", "Con:", "Runs:", "Recommend:"):
        assert needle in card["decision_card"]
    assert "decision_card" not in chore
