# Source Record: Andrew Gallant, "ripgrep is faster than {grep, ag, git grep, ucg, pt, sift}"

- **Full citation:** Gallant, Andrew (BurntSushi, ripgrep author). "ripgrep is faster than {grep, ag, git grep, ucg, pt, sift}". Blog post, 2016 (original benchmark post; still the author's canonical methodology reference). Read 2026-12-10.
- **URL:** https://burntsushi.net/ripgrep/ (redirected from https://blog.burntsushi.net/ripgrep/)
- **Date accessed:** 2026-12-10
- **Evidence level:** maintainer benchmark (primary, dated)
- **Perspective:** practitioner (tool author)
- **Track:** T1 local index engines

## Verified Quote(s)

1. "The English sample is around 1GB and the Russian sample is around 1.6GB, so the benchmark timings aren't directly comparable."
2. subtitles_literal, rg, pattern `Sherlock Holmes`: "0.268 +/- 0.000 (lines: 629)"
3. "Every benchmarked command is run three times before being measured as a "warm up." Specifically, this is to ensure that the corpora being searched is already in the operating system's page cache."
4. "`rg` takes an empirical approach here and enables memory map searching when it knows it only needs to search a few files, and otherwise searches using an intermediate buffer."

## Key finding

Warm-cache single-file literal search ran at roughly 1 GB in 0.27 s (about 3.7 GB/s) on 2016 hardware. All published numbers are warm-cache by design. For a 2 GB transcript corpus that fits in RAM, a warm full scan is plausibly sub-second to a few seconds, but the corpus here is 1,644 files (many directories), where rg uses buffered reads rather than mmap, and the benchmark is dated and not on Apple Silicon. No local measurement was possible in this track (no shell); the number must be re-measured on the host.

Access status: live (via redirect)
