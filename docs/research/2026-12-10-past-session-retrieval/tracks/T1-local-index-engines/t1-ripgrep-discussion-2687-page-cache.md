# Source Record: ripgrep discussion #2687, "Why the second search can be faster much than the first time?"

- **Full citation:** BurntSushi/ripgrep GitHub Discussions #2687, maintainer reply by Andrew Gallant. Read 2026-12-10.
- **URL:** https://github.com/BurntSushi/ripgrep/discussions/2687
- **Date accessed:** 2026-12-10
- **Evidence level:** maintainer statement in issue tracker
- **Perspective:** boots-on-the-ground
- **Track:** T1 local index engines

## Verified Quote(s)

1. "all modern operating systems have a cache of the contents of recently read files in main memory."
2. "Reading from RAM is typically much faster (by orders of magnitude, depending on how slow your disk is)."
3. "it's also possible that the majority of the speed-up can be explained by simple caching."
4. "When benchmarking greps, it's typical to focus on the cache case for a few reasons:"
5. "The uncached case is _typically_ just going to be blocked on waiting for disk to return data."

## Key finding

The maintainer states that cold-cache grep is disk-bound and that most observed speed differences between first and second runs are page cache. No numbers were given. For this corpus the implication is that the first query after a reboot or memory pressure pays disk read of ~2 GB (on Apple Silicon NVMe, single-digit seconds is plausible but unmeasured here), and every later query pays only the scan. An index does not need to beat warm rg on speed; it needs to beat it on output volume and ranking.

Access status: live
