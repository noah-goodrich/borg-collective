# Source Card: Session history and memory in Codex CLI, Cursor, Cline, Aider

**Citation:**
- (a) OpenAI. "Memories." Codex / ChatGPT docs (redirected from developers.openai.com/codex/memories).
- (b) Cursor community forum thread "Are my memories gone?" (#144057), reply by @deanrie, 2025-11-25.
- (c) Cline. "Task management." docs.cline.bot.
- (d) Aider configuration, via secondary sources (DEV Community guide; sample .env) — official options page not read.

**URL:** (a) https://learn.chatgpt.com/docs/customization/memories.md?surface=app (b) https://forum.cursor.com/t/are-my-memories-gone/144057 (c) https://docs.cline.bot/core-workflows/task-management.md (d) https://dev.to/yigit-konur/complete-guide-how-to-set-ai-coding-rules-for-aider-2j11 ; https://aider.chat/docs/config/options.html (not fetched)

**Date accessed:** 2026-12-10

**Perspective category:** Institutional/vendor (a, c), Boots-on-the-ground (b), Practitioner/secondary (d)

**Quote fidelity:** extracted by WebFetch summarizer; verify. (b) poster role not shown on the page; search snippets describe the poster as Cursor staff.

## Verbatim quotes

1. "Codex can turn useful context from eligible prior chats into local memory files." (a)
2. "Codex waits until a chat has been idle long enough to avoid summarizing work that's still in progress." (a)
3. "Codex skips active or short-lived sessions, redacts secrets from generated memory fields." (a)
4. "Local Codex memories are off by default." (a)
5. "Treat memories as a helpful recall layer, not as the only source for rules that must always apply." (a)
6. "The Memories feature was intentionally removed starting from version 2.1.x." (b)
7. "The fuzzy search looks across everything: your prompts, Cline's responses, code snippets, and file names." (c)

## Relevance note

Peers split three ways. Codex (2026) derives memories from past threads in the background after idle, off by default, redacts secrets, excludes chats that used external context, and injects them into future sessions; session logs remain JSONL under `~/.codex/sessions` with a `codex resume` picker. Cursor shipped agent-written "Memories" in 1.0 (2025) and removed the feature's UI in 2.1 (Nov 2025), steering users to export memories into Rules, i.e., back to hand-curated files; a later staff reply (per search snippets) said only the UI was removed. Cline offers human-facing fuzzy full-text search over task history and a "Memory Bank" that is just a convention of markdown files the agent must read at every task start. Aider keeps a plain markdown transcript per project (`.aider.chat.history.md`) and does not restore it by default (`restore-chat-history: false` per secondary sources). No peer exposes raw-history search to its own agent as a built-in tool; where peers automate memory, it is derived summaries injected at start.
