# Source Record: ripgrep GUIDE.md

- **Full citation:** BurntSushi/ripgrep, GUIDE.md (user guide), master branch. Read 2026-12-10.
- **URL:** https://github.com/BurntSushi/ripgrep/blob/master/GUIDE.md
- **Date accessed:** 2026-12-10
- **Evidence level:** official documentation
- **Perspective:** institutional (project docs)
- **Track:** T1 local index engines

## Verified Quote(s)

1. "Search compressed files (gzip, bzip2, lzma, xz, lz4, brotli, zstd). This is disabled by default." (-z/--search-zip)
2. "Globs are interpreted in exactly the same way as `.gitignore` patterns."
3. "-M/--max-columns: Limit the length of lines printed by ripgrep."
4. "-c/--count: Report a count of total matched lines."
5. "a preprocessor is any type of command that can be run to transform the input of every file"

## Key finding

The flags that matter for JSONL transcripts are `-M/--max-columns` (a matching JSONL line can be megabytes; without it one hit can flood context), `-o` with a bounded regex such as `.{0,200}PATTERN.{0,200}` for snippets, `-c`/`-l` for counting before reading, `-g` globs to scope by project directory, `-z` to search compressed archives (so old transcripts could be zstd-compressed and still searched), and `--pre` to run a normalizer per file. The GUIDE page did not cover `--json` or `-m`; those are documented in `rg --help`/man page (not fetched here).

Access status: live
