# Source Record: Loading SQLite extensions in Python on macOS (Simon Willison TIL; CPython bpo-44997)

- **Full citation:** Willison, Simon. "Loading SQLite extensions in Python on macOS", TIL; CPython commit "bpo-44997: macOS does not support loadable SQLite extensions (GH-27979)", python-checkins, August 2021. Read 2026-12-10.
- **URL:** https://til.simonwillison.net/sqlite/sqlite-extensions-python-macos ; https://www.python.org/pipermail/python-checkins/2021-August/172034.html
- **Date accessed:** 2026-12-10
- **Evidence level:** practitioner note plus upstream commit title
- **Perspective:** boots-on-the-ground
- **Track:** T1 local index engines

## Verified Quote(s)

1. "AttributeError: 'sqlite3.Connection' object has no attribute 'enable_load_extension'"
2. "The fix is to install Python using Homebrew, and then use **that** version of Python."
3. Commit title: "bpo-44997: macOS does not support loadable SQLite extensions (GH-27979)"

## Key finding

macOS arm64 specific: FTS5 is built into SQLite and needs no extension loading, but sqlite-vec (or any loadable extension) fails under Apple's system SQLite and some Python builds. qmd's README independently requires `brew install sqlite` on macOS for the same reason. A pure-FTS5 index works with stock Python's sqlite3 and the host's sqlite3 3.54; adding vectors adds a Homebrew-Python (or brew sqlite) dependency, which also matters for running the same tooling under Cortex Code CLI.

Access status: live
