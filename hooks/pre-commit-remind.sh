#!/usr/bin/env bash
# pre-commit-remind.sh — PreToolUse hook (Bash): REMINDS at `git commit`, BLOCKS at the review request.
#
# Why it blocks now: measured across 100 recent committing sessions, /simplify ran in 11. The commit-time
# reminder never blocks and ends "If yes, proceed", and docs/infoviz/research/2026-08-10-dashboards-operational/
# 04-empirical-test.md rated it FAIL on actionability. In orchestrated work the commit and push are often
# delegated, so the reminder never reaches the session that asks a human to review, and two reviewers then found
# obvious bugs in a PR that self-review had passed. So the reminder stays, and the gate sits where a human is
# asked to look:
#   - `gh pr ready` (not `--undo`), `gh pr edit ... --add-reviewer ...`, and `gh pr create` unless it is a draft
#     (`--draft` / `-d`) with no `--reviewer` / `-r`.
# The command is tokenised with shlex (through `&&`, `;`, `|`, newlines, `cd x &&`, `bash -c '...'`), so words
# inside a quoted --body never change the decision. The code under review is HEAD of the cwd (or of the dir a
# `cd` names) for `gh pr create`, or the PR head (`gh pr view <arg> --json headRefOid`) for `ready` / `edit` with
# an argument.
#
# MARKER CONTRACT (shared with a team plugin that has no borg dependency; do not change): a pre-review pass is
# an empty file named by the commit's TREE sha in `<git-common-dir>/pre-review/`, the common dir resolved to an
# absolute path so every worktree of a repo shares it and it lives outside the work tree. Keyed by tree, so a
# message-only amend or a content-neutral rebase keeps the pass and any content change invalidates it. Record:
#   d=$(git rev-parse --path-format=absolute --git-common-dir)/pre-review && mkdir -p "$d" && touch "$d/$(git rev-parse HEAD^{tree})"
#
# Contract: a block is exit 2 with the reason on stderr. Fails OPEN (exit 0, silent) when the cwd is not a git
# repo, git or python3 is missing, or the payload does not parse. Kill switch: BORG_PRE_REVIEW_GATE=0. The fast
# path is pure bash builtins: a payload without both `gh` and `pr` never reaches Python, and one without
# `git commit` forks nothing at all.

set -uo pipefail

INPUT=""
IFS= read -r -d "" INPUT || true

if [[ "${BORG_PRE_REVIEW_GATE:-1}" != "0" && "$INPUT" == *gh* && "$INPUT" == *pr* ]] \
    && command -v python3 >/dev/null 2>&1 && command -v git >/dev/null 2>&1; then
    # Read with `read -d ""` outside any command substitution: bash 3.2 mis-parses a heredoc nested in $( )
    # when it holds a backtick or an unbalanced quote (see tests/hook_bash32_parse.bats).
    read -r -d "" GATE <<'PY' || true
import json, os, re, shlex, subprocess, sys

OPERATORS = set(";&|()\n")
SHELLS = ("bash", "sh", "zsh", "dash", "ksh")
ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
VALUE_FLAGS = {
    "-R", "-B", "-F", "-a", "-b", "-l", "-m", "-p", "-r", "-t", "-H", "-T",
    "--repo", "--base", "--head", "--body", "--body-file", "--assignee", "--label", "--milestone", "--project",
    "--reviewer", "--title", "--template", "--add-assignee", "--add-label", "--add-project", "--add-reviewer",
    "--remove-assignee", "--remove-label", "--remove-project", "--remove-reviewer", "--remove-milestone",
}
KILL = "BORG_PRE_REVIEW_GATE=0"
RECORD = ('d=$(git rev-parse --path-format=absolute --git-common-dir)/pre-review && mkdir -p "$d" && '
          'touch "$d/$(git rev-parse %s^{tree})"')


class Deny(Exception):
    pass


def strip_heredocs(cmd):
    out, lines, i = [], cmd.split("\n"), 0
    while i < len(lines):
        out.append(lines[i])
        for m in re.finditer(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1", lines[i]):
            tag, j = m.group(2), i + 1
            while j < len(lines) and lines[j].strip() != tag:
                j += 1
            i = j
        i += 1
    return "\n".join(out)


def tokens(cmd):
    try:
        lex = shlex.shlex(cmd, posix=True, punctuation_chars=";&|()\n")
        lex.whitespace = " \t\r"
        lex.whitespace_split = True
        return list(lex)
    except ValueError:
        return re.split(r"\s+|(?<=[;&|])|(?=[;&|])", cmd)


def segments(toks):
    seg = []
    for t in toks:
        if t and set(t) <= OPERATORS:
            if seg:
                yield seg
            seg = []
        elif t:
            seg.append(t)
    if seg:
        yield seg


def positional(args):
    skip = False
    for a in args:
        if skip:
            skip = False
        elif a in VALUE_FLAGS:
            skip = True
        elif not a.startswith("-"):
            return a
    return None


def has_flag(args, longs, shorts):
    for a in args:
        name = a.split("=", 1)[0]
        if name in longs:
            return not (("=" in a) and a.split("=", 1)[1].lower() in ("false", "0"))
        if any(a.startswith("-" + s) and not a.startswith("--") for s in shorts):
            return True
    return False


def classify(words):
    """Return (kind, arg) when words is a review request, else None."""
    while words and (ASSIGN_RE.match(words[0]) or words[0] in ("command", "env", "exec", "time", "nohup")):
        words = words[1:]
    if not words:
        return None
    base = os.path.basename(words[0])
    if base in SHELLS and "-c" in words[1:-1]:
        return ("shell", words[words.index("-c") + 1])
    if base != "gh":
        return None
    rest = words[1:]
    i = 0
    while i < len(rest) and rest[i].startswith("-"):
        i += 2 if rest[i] in ("-R", "--repo") else 1
    rest = rest[i:]
    if len(rest) < 2 or rest[0] != "pr":
        return None
    sub, args = rest[1], rest[2:]
    if sub == "ready":
        return None if has_flag(args, ("--undo",), ()) else ("ready", positional(args))
    if sub == "edit":
        return ("edit", positional(args)) if has_flag(args, ("--add-reviewer",), ()) else None
    if sub == "create":
        draft = has_flag(args, ("--draft",), ()) or "-d" in args
        reviewer = has_flag(args, ("--reviewer",), ("r",))
        return None if draft and not reviewer else ("create", None)
    return None


def find_requests(cmd, cwd, depth=0):
    reqs = []
    cur = cwd
    if depth > 3:
        return reqs
    for seg in segments(tokens(strip_heredocs(cmd))):
        if seg[0] == "cd" and len(seg) >= 2:
            cur = os.path.expanduser(seg[1]) if os.path.isabs(os.path.expanduser(seg[1])) else os.path.join(cur, seg[1])
            continue
        hit = classify(seg)
        if hit is None:
            continue
        if hit[0] == "shell":
            reqs.extend(find_requests(hit[1], cur, depth + 1))
        else:
            reqs.append((hit[0], hit[1], cur))
    return reqs


def git(args, cwd):
    return subprocess.run(["git"] + args, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          universal_newlines=True)


def common_dir(cwd):
    r = git(["rev-parse", "--path-format=absolute", "--git-common-dir"], cwd)
    if r.returncode != 0 or not r.stdout.strip():
        r = git(["rev-parse", "--git-common-dir"], cwd)
        if r.returncode != 0:
            return None
        return os.path.join(cwd, r.stdout.strip())
    return r.stdout.strip()


def check(kind, arg, cwd):
    if not os.path.isdir(cwd):
        return
    cdir = common_dir(cwd)
    if cdir is None:
        return                      # not a git repo: fail open
    what = {"create": "`gh pr create` (non-draft or with a reviewer)", "ready": "`gh pr ready`",
            "edit": "`gh pr edit --add-reviewer`"}[kind]
    rev = "HEAD"
    if arg and kind in ("ready", "edit"):
        r = subprocess.run(["gh", "pr", "view", arg, "--json", "headRefOid", "-q", ".headRefOid"], cwd=cwd,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        oid = r.stdout.strip()
        if r.returncode != 0 or not oid or git(["cat-file", "-e", oid + "^{commit}"], cwd).returncode != 0:
            raise Deny("pre-review gate: blocked %s. Could not resolve the head commit of PR '%s' in %s (gh failed, "
                       "or the commit is not in the local repo), so the code under review cannot be checked. Fix: "
                       "`git fetch` the PR head or check out its branch there, then retry. Kill switch: %s."
                       % (what, arg, cwd, KILL))
        rev = oid
    t = git(["rev-parse", rev + "^{tree}"], cwd)
    if t.returncode != 0:
        return                      # no commits yet: fail open
    tree = t.stdout.strip()
    if os.path.exists(os.path.join(cdir, "pre-review", tree)):
        return
    raise Deny(
        "pre-review gate: blocked %s. The code at tree %s (%s in %s) has no recorded pre-review pass.\n"
        "A pre-review is: run /simplify over the whole branch diff (base...HEAD, not HEAD~1); grep docs and "
        "comments for wording the change made stale; have a blind reviewer read the diff cold; and write an "
        "executable probe that tries to break the change. When all four are done, record the pass (from %s):\n"
        "  %s\n"
        "The pass is keyed by tree, so a message-only amend keeps it and any content change needs a new one. "
        "Kill switch: %s."
        % (what, tree[:10], "PR head " + rev[:10] if rev != "HEAD" else "HEAD", cwd, cwd, RECORD % rev, KILL))


def main():
    try:
        data = json.loads(sys.stdin.read())
    except ValueError:
        return 0
    ti = data.get("tool_input") if isinstance(data, dict) else None
    cmd = ti.get("command") if isinstance(ti, dict) else None
    if not isinstance(cmd, str) or "gh" not in cmd:
        return 0
    cwd = data.get("cwd") if isinstance(data.get("cwd"), str) and data.get("cwd") else os.getcwd()
    try:
        for kind, arg, d in find_requests(cmd, cwd):
            check(kind, arg, d)
    except Deny as exc:
        sys.stderr.write(str(exc) + "\n")
        return 2
    return 0


try:
    rc = main()
except Exception:
    rc = 0                          # fail open on any internal error
sys.exit(rc)
PY
    printf '%s' "$INPUT" | python3 -I -c "$GATE"
    rc=$?
    [[ $rc -eq 2 ]] && exit 2
fi

if [[ "$INPUT" == *"git commit"* ]]; then
    COMMAND=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null || echo "")
    CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // ""' 2>/dev/null || echo "")
    case "$COMMAND" in
        *"git commit"*)
            case "$COMMAND" in
                *"--dry-run"*) exit 0 ;;
            esac
            MSG="WORKFLOW REMINDER: About to commit. Have you run /simplify on the changed code this session? If yes, proceed. If not, run /simplify first — it catches reuse and quality issues before they land in git history."
            if [[ -n "$CWD" && -f "$CWD/PROJECT_PLAN.md" ]]; then
                MSG="$MSG Also: have you run /borg-assimilate to verify acceptance criteria are met?"
            fi
            jq -n --arg msg "$MSG" '{
                "hookSpecificOutput": {
                    "hookEventName": "PreToolUse",
                    "additionalContext": $msg
                }
            }'
            ;;
    esac
fi

exit 0
