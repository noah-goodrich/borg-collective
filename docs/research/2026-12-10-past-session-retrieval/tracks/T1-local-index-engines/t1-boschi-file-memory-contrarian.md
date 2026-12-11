# Source Record: Nicolò Boschi, "File-based agent memory: great demo, good luck in production"

- **Full citation:** Boschi, Nicolò. Newsletter post on Buttondown. Undated in capture. Read 2026-12-10.
- **URL:** https://buttondown.com/nicoloboschi/archive/file-based-agent-memory-great-demo-good-luck-in/
- **Date accessed:** 2026-12-10
- **Evidence level:** opinion piece by a vendor (author sells a structured memory product, disclosed)
- **Perspective:** contrarian
- **Track:** T1 local index engines

## Verified Quote(s)

1. "Files are a necessary foundation - but the claim they're sufficient is marketing."
2. "Your repo has 2,500+ files and indexing degrades"
3. "Not because it hit token limits, but because relevant information lands in the attention dead zone."

## Key finding

Argues file-plus-grep memory degrades gradually past a few thousand files and ~100K tokens of total context, especially for multi-hop and temporal questions. No controlled measurements are given and the author has a commercial interest. Relevant as the contrarian case: this corpus (~1.6k transcript files plus ~1k markdown, ~2 GB) is above the scale where the author claims degradation starts, so the claim cannot be dismissed on scale grounds; it is unproven, not refuted.

Access status: live
