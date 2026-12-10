# Source Card: Claude Code issue #62272 and cluster, transcripts deleted despite cleanupPeriodDays

**Citation:** anthropics/claude-code issue #62272, "[BUG] Chat JSONLs deleted from ~/.claude/projects/ despite cleanupPeriodDays set high — appears triggered by updates/restarts", opened 2026-05-25, closed 2026-08-19 as duplicate of #41458. Related titles (via mirror search results, not read in full): #41458 "cleanupPeriodDays: 99999 ignored — 490 sessions silently deleted despite explicit setting"; #62250 "Session transcripts silently deleted by cleanupPeriodDays (keyed on file mtime)"; #45903 "--setting-sources local causes cleanup to ignore cleanupPeriodDays".

**URL:** https://github.com/anthropics/claude-code/issues/62272 ; https://claudeissues.com/issue/41458-bug-cleanupperioddays-99999-ignored-490-sessions-silently-deleted-despite-explic

**Date accessed:** 2026-12-10

**Perspective category:** Boots-on-the-ground

**Quote fidelity:** extracted by WebFetch summarizer; verify

## Verbatim quotes

1. "Local Claude Code chat transcripts (JSONL files under `~/.claude/projects/<encoded-cwd>/`) are being deleted from disk without warning, in conditions the documented `cleanupPeriodDays` setting is supposed to prevent." (issue #62272 body)
2. "Closing as a duplicate of #41458 — please follow and 👍 that issue instead so we can track it in one place." (bcherny, collaborator, 2026-08-19)

## Relevance note

Transcripts are not a reliable long-term store even with retention raised: multiple reports describe silent deletion when settings fail validation, under certain flags, or on mtime. The official docs (claude-directory card) also say the sweep pauses when it "can't safely determine the retention period", which implies the reported failure path was later hardened, but no maintainer root cause is recorded here. Design implication for "native files are the source of truth": if transcripts are the source, they may need an archive copy outside `~/.claude/projects` (episodic-memory does exactly this), or the durable source should be distilled artifacts the user owns (checkpoints, plans) rather than raw transcripts.
