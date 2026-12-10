# Source Record: ripgrep-all (rga) README

- **Full citation:** phiresky/ripgrep-all GitHub README. Read 2026-12-10.
- **URL:** https://github.com/phiresky/ripgrep-all
- **Date accessed:** 2026-12-10
- **Evidence level:** project documentation
- **Perspective:** practitioner
- **Track:** T1 local index engines

## Verified Quote(s)

1. "rga: ripgrep, but also search in PDFs, E-Books, Office documents, zip, tar.gz, etc."
2. "By default, rga caches the extracted text, if it is small enough, to a database in"
3. "rga will recursively descend into archives and match text in every file type it knows."

Facts: adapters for pandoc, poppler, ffmpeg, zip, decompress, tar, sqlite; cache at `~/Library/Caches/ripgrep-all` on macOS; `brew install rga`; ~10.0k stars, 64 open issues at read time; no release date visible in the capture.

## Key finding

rga adds extraction adapters for binary formats and caches extracted text, but it is not an index: plain-text JSONL and markdown are already searchable by rg, so rga adds nothing for this corpus except the decompress adapter (which rg `-z` already covers). Excluded as not relevant beyond that note.

Access status: live
