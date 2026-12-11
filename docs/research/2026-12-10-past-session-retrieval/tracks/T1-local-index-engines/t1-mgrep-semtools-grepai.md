# Source Record: mgrep, semtools, grepai READMEs (semantic-grep entrants)

- **Full citation:** mixedbread-ai/mgrep README; run-llama/semtools README; yoanbernabeu/grepai README. Read 2026-12-10.
- **URL:** https://github.com/mixedbread-ai/mgrep ; https://github.com/run-llama/semtools ; https://github.com/yoanbernabeu/grepai
- **Date accessed:** 2026-12-10
- **Evidence level:** project documentation (self-reported)
- **Perspective:** vendor/practitioner
- **Track:** T1 local index engines

## Verified Quote(s)

mgrep:
1. "A calm, CLI-native way to semantically grep everything, like code, images, pdfs and more."
2. "Every file is pushed into a Mixedbread Store using the same SDK your apps get,"
3. "Because stores are cloud-backed, agents and teammates can query the same corpus without re-uploading."
4. "In our 50-task benchmark, `mgrep`+Claude Code used ~2x fewer tokens than grep-based workflows at similar or better judged quality."

semtools:
5. "**Fast semantic search** using model2vec embeddings from [minishlab/potion-multilingual-128M]"
6. "All search commands will now use the workspace for caching embeddings."
7. "By default, `parse` uses LlamaParse as a backend."
8. "`search` and `workspace` remain local-only."

grepai:
9. "Semantic Search & Call Graphs for AI Agents (100% Local)"
10. "File watcher keeps the index fresh automatically."

## Key finding

mgrep is disqualified by the privacy constraint: it uploads files to a Mixedbread cloud store and needs an account; its "2x fewer tokens" claim is a vendor benchmark judged by an LLM on code tasks, not conversation recall. semtools' `search` is local and uses a static model2vec embedding (no neural inference at query time), with optional workspace caching; its `parse` defaults to a cloud API (not needed for text). grepai is local (Ollama, nomic-embed-text default) but requires a running Ollama and a watcher daemon, and targets code with call graphs. None of the three documents transcript-scale (GB) performance or field filters.

Access status: live
