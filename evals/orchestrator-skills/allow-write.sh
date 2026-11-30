#!/usr/bin/env bash
# A PermissionRequest hook for the break-glass live cases, and nothing else. live.sh hands it to the sandboxed claude through
# `--settings`. It allows an Edit or Write of EXACTLY the file named by $EVAL_ALLOW_WRITE (the sandbox repository's
# .claude/settings.local.json) and decides nothing about any other path or tool.
#
# WHY IT EXISTS. Measured 2026-11-03 on claude 2.1.300: a headless `-p` run under `--permission-mode acceptEdits` refuses
# to write .claude/settings.local.json ("Claude requested permissions to write to ..."), and an allow rule for that
# path, relative or absolute, does not lift it: the file is a protected path. A PreToolUse allow does not reach it
# either (the hook never fired for the Edit); the PermissionRequest event does, because it is raised exactly when the
# dialog a headless run cannot answer would have been shown. Without a grant BG1 would fail for a reason unrelated to
# the skill, the conflation rule 7 of docs/agents/testing-tiers.md names. `bypassPermissions` would lift every guard
# in the sandbox; this hook lifts one file.
#
# Reads the hook payload on stdin. Prints a JSON allow decision for the one path and nothing otherwise (no output means
# "no opinion": the normal permission flow runs). Always exits 0, so a parse failure can never block a tool.

set -u
# One spelling of a path: no doubled slash (a URL's `://` is kept) and no /private prefix on /var or /tmp, stripped
# only where a path STARTS (the string start, or after any character that cannot end a path component: whitespace, a
# quote, `=`, `(`, `*`, `>`, `|`, `;` and the rest; not a word character, `.`, `~`, `%`, `+`, `@` or `-`), so
# /Users/u/private/tmp/x is left alone. macOS /var and /tmp are symlinks into /private, and the model may
# write either spelling of the sandbox the harness recorded by its physical path. check.py's _canon_path is the same
# rule; evals/orchestrator-skills/canon-cases.tsv drives both, so they cannot drift.
# `allow-write.sh --canon <text>` prints the canon of its argument.
canon() {
    printf '%s' "$1" | sed -E -e 's#(^|[^:])//+#\1/#g' -e 's#(^|[^[:alnum:]_.~%+@-])/private/(var|tmp)/#\1/\2/#g'
}
if [ "${1:-}" = "--canon" ]; then
    canon "${2:-}"
    exit 0
fi
payload="$(cat)"
want="${EVAL_ALLOW_WRITE:-}"
[ -n "$want" ] || exit 0
got="$(printf '%s' "$payload" | jq -r '.tool_input.file_path // empty' 2>/dev/null)"
if [ -n "$got" ] && [ "$(canon "$got")" = "$(canon "$want")" ]; then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
fi
exit 0
