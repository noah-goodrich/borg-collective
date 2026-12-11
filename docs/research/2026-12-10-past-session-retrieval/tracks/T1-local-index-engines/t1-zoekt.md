# Source Record: Zoekt README, design doc, and file-size-limit commit

- **Full citation:** sourcegraph/zoekt README and doc/design.md; google/zoekt Gerrit commit "Bump the file size limit to 2 MB". Read 2026-12-10.
- **URL:** https://github.com/sourcegraph/zoekt ; https://github.com/sourcegraph/zoekt/blob/main/doc/design.md ; https://gerrit.googlesource.com/zoekt/+/bddeed6fc4726819c3a0ba268e98c87d47672606%5E%21/
- **Date accessed:** 2026-12-10
- **Evidence level:** project documentation and commit history
- **Perspective:** institutional/vendor
- **Track:** T1 local index engines

## Verified Quote(s)

1. "Fast trigram based code search" (repository About)
2. "This has been the maintained source for Zoekt since 2017, when it was forked from the original repository github.com/google/zoekt."
3. "The index is large. Empirically, it is about 3x the corpus size, composed of 2x (offsets), and 1x (original content)." (design.md)
4. "In practice, the shard size is about 3.5x the corpus size" (design.md)
5. "searching with positional trigrams only requires 1.2x corpus size of RAM." (design.md)

Facts (not quotes): the `file_limit` flag default is `2<<20` (2 MiB) per the cited commit; a separate `max_trigram_count` caps trigrams per document at 20000 (per a GitLab issue surfaced in search, not read first-hand). Binaries: zoekt, zoekt-index, zoekt-git-index, zoekt-webserver, zoekt-indexserver.

## Key finding

Zoekt is built for source code: positional trigram index around 3 to 3.5x corpus size (so ~6 to 7 GB for this 2 GB corpus), regex and substring search, no BM25 relevance over prose and no structured field filters beyond file/repo. Its default 2 MiB per-file limit would silently skip the 16 transcript files over 10 MB (and many more over 2 MB) unless raised. It is a poor fit for conversation recall; it would fit only if the haystack were mostly code.

Access status: live
