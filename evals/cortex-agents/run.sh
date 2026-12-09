#!/usr/bin/env bash
# Offline harness for borg's agents, model guard and run logger in Cortex Code. THIS FILE NEVER REACHES A MODEL.
# The live half is live.sh (headless Cortex, a developer command that spends credits, never CI); it records one
# sanitized run to recorded/, and this harness grades and replays that recording deterministically:
#
#   RECORDED  check.py grade recorded/: the claims the live run measured still hold in the recording (A1-A4: a
#             borg-collective:<name> agent resolves to its installed copy and pin, `effort:` is ignored for the
#             session's, a per-call full id is honored and an alias is not; G0-G5: the guard's live decisions;
#             L1-L3: the logger's live rows).
#   REPLAY    check.py replay recorded/ <repo>: THIS checkout's guard and logger, run on the recorded Cortex
#             payloads and histories, decide and write what they did live (R1, R2). A hook change that would act
#             differently on real Cortex input turns this red.
#   KNOWN-BAD every mutation in check.py MUTATIONS (a fact or a fix made false in a copy of the recording) must be
#             rejected by the check it targets; a check that passes everything turns this red.
#   SANITIZE  this repository is public: check.py sanitize must refuse a run that would record an account host, and
#             must accept the recording itself.
#   RESEARCH  the guard's research-tools exception on recorded Cortex histories (recorded/research/, issue #485): a
#             session whose history holds a `skill` tool use of research-tools:research may dispatch
#             research-tools:research-analyst and the bare research-analyst; one without it is denied both.
#   FLOORS    a recording that is missing or unscripted is a failure, never a skip.
#
# Flags (shared by every harness `make eval` globs; an unknown flag exits 2):
#   --skip-model, --skip-network   ACCEPTED AND INERT -- nothing here reads the model or the wire.
#
# Environment (for the bats cases that mutate a COPY of this directory):
#   BORG_EVAL_REPO     the checkout whose hooks/ the replay runs   (default: two levels above this file)
#   BORG_EVAL_PYTHON   the interpreter for check.py                (default: $REPO/.venv/bin/python, then python3)

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${BORG_EVAL_REPO:-$(cd "$HERE/../.." && pwd)}"

while [ $# -gt 0 ]; do
    case "$1" in
        --skip-model|--skip-network) ;;
        -h|--help) echo "usage: evals/cortex-agents/run.sh [--skip-model] [--skip-network]"; exit 0 ;;
        *) echo "unknown flag: $1" >&2; exit 2 ;;
    esac
    shift
done

if [ ! -f "$REPO/borg.zsh" ]; then
    echo "ERROR: REPO does not look like the borg-collective checkout: $REPO" >&2
    exit 2
fi
if [ -n "${BORG_EVAL_PYTHON:-}" ]; then
    PYTHON="$BORG_EVAL_PYTHON"
elif [ -x "$REPO/.venv/bin/python" ]; then
    PYTHON="$REPO/.venv/bin/python"
else
    PYTHON="python3"
fi

OUT="$REPO/evals/cortex-agents/out"
rm -rf "$OUT"
mkdir -p "$OUT"
REC="$HERE/recorded"

PASS=0; FAIL=0; SKIPPED=0
ok()  { echo "  PASS  $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL  $1"; FAIL=$((FAIL+1)); }
skip() { echo "  SKIP  $1"; SKIPPED=$((SKIPPED+1)); }

# research_case <label> <session-id> <subagent_type> <expected exit>: this checkout's guard on a Cortex Task payload whose
# transcript_path names `<id>.json` while only the recorded `<id>.history.jsonl` exists.
research_case() {
    local label="$1" sid="$2" st="$3" want="$4" tp rc
    tp="$OUT/research/$sid.json"
    jq -nc --arg st "$st" --arg tp "$tp" '{hook_event_name:"PreToolUse", tool_name:"Task",
        tool_input:{subagent_type:$st, model:"opus"}, transcript_path:$tp}' > "$OUT/research/$sid.payload"
    CORTEX_PROJECT_DIR=/work bash "$REPO/hooks/borg-agent-model-guard.sh" < "$OUT/research/$sid.payload" > /dev/null 2>&1
    rc=$?
    if [ "$rc" -eq "$want" ]; then ok "research $label (exit $rc)"; else bad "research $label: exit $rc, wanted $want"; fi
}

# Turn check.py's `CHECK pass|fail|skip <id> <message>` lines into PASS/FAIL/SKIP, prefixed with $1.
tally() {
    local prefix="$1" file="$2" verdict id msg
    while read -r _ verdict id msg; do
        case "$verdict" in
            pass) ok "$prefix $id: $msg" ;;
            fail) bad "$prefix $id: $msg" ;;
            skip) skip "$prefix $id: $msg" ;;
        esac
    done < <(grep '^CHECK ' "$file")
}

run_cases() {
    if [ ! -f "$REC/meta.json" ]; then
        bad "no recording at $REC: run evals/cortex-agents/live.sh --record"
        return
    fi

    # RECORDED
    "$PYTHON" "$HERE/check.py" grade "$REC" > "$OUT/grade.txt" 2>&1
    rc=$?
    tally recorded "$OUT/grade.txt"
    [ "$rc" -eq 3 ] && bad "recorded: premise broken -- $(grep '^PREMISE' "$OUT/grade.txt" | head -1)"
    [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ] || [ "$rc" -eq 3 ] || bad "recorded: check.py grade exited $rc"

    # REPLAY
    "$PYTHON" "$HERE/check.py" replay "$REC" "$REPO" > "$OUT/replay.txt" 2>&1
    rc=$?
    tally replay "$OUT/replay.txt"
    [ "$rc" -eq 3 ] && bad "replay: premise broken -- $(grep '^PREMISE' "$OUT/replay.txt" | head -1)"

    # RESEARCH
    if [ ! -d "$REC/research" ]; then
        bad "research: no recording at $REC/research"
    elif ! command -v jq >/dev/null 2>&1; then
        skip "research: jq not found, so the research payloads cannot be built here"
    else
        mkdir -p "$OUT/research"
        cp "$REC"/research/*.history.jsonl "$OUT/research/"
        research_case "skill ran: research-tools:research-analyst allowed" 00000000-0000-4000-8000-000000000031 research-tools:research-analyst 0
        research_case "skill ran: bare research-analyst allowed" 00000000-0000-4000-8000-000000000031 research-analyst 0
        research_case "no skill: research-tools:research-analyst denied" 00000000-0000-4000-8000-000000000032 research-tools:research-analyst 2
        research_case "no skill: bare research-analyst denied" 00000000-0000-4000-8000-000000000032 research-analyst 2
    fi

    # KNOWN-BAD: each mutation must be rejected by its own check, and only a FAIL counts as rejected.
    local kind target
    while read -r kind target; do
        [ -n "$kind" ] || continue
        if ! "$PYTHON" "$HERE/check.py" mutate "$REC" "$kind" "$OUT/bad-$kind" > "$OUT/bad-$kind.log" 2>&1; then
            bad "known-bad $kind: the mutation could not be built -- $(head -1 "$OUT/bad-$kind.log")"
            continue
        fi
        "$PYTHON" "$HERE/check.py" grade "$OUT/bad-$kind" > "$OUT/bad-$kind.txt" 2>&1
        if grep -q "^CHECK fail $target " "$OUT/bad-$kind.txt"; then
            ok "known-bad $kind is rejected by $target"
        else
            bad "known-bad $kind PASSED $target; that check no longer discriminates"
        fi
    done < <("$PYTHON" -c 'import sys; sys.path.insert(0, sys.argv[1]); import check
for k, v in check.MUTATIONS.items(): print(k, v)' "$HERE")

    # SANITIZE: this repository is public, so the refusal that keeps a leak out of recorded/ must fire on a planted
    # account host and must not fire on the recording itself.
    rm -rf "$OUT/leaky" "$OUT/leaky-out" "$OUT/clean-out"
    cp -R "$REC" "$OUT/leaky"
    printf '%s\n' '{"type":"assistant","parent_tool_use_id":null,"message":{"role":"assistant","content":[{"type":"text","text":"see https://xy12345.snowflakecomputing.com"}]}}' \
        >> "$OUT/leaky/stream-guarded.jsonl"
    "$PYTHON" "$HERE/check.py" sanitize "$OUT/leaky" "$OUT/leaky-out" > "$OUT/leaky.txt" 2>&1
    rc=$?
    if [ "$rc" -eq 3 ] && grep -q 'sanitize refused' "$OUT/leaky.txt" && [ ! -e "$OUT/leaky-out" ]; then
        ok "sanitize refuses a run that would record an account host, and writes nothing"
    else
        bad "sanitize did not refuse a planted account host (exit $rc)"
    fi
    if "$PYTHON" "$HERE/check.py" sanitize "$REC" "$OUT/clean-out" > "$OUT/clean.txt" 2>&1; then
        ok "sanitize accepts the recording itself (nothing in it needs refusing)"
    else
        bad "sanitize refuses the committed recording -- $(head -1 "$OUT/clean.txt")"
    fi
}

if ! command -v "$PYTHON" >/dev/null 2>&1; then
    skip "interpreter '$PYTHON' not found -- set BORG_EVAL_PYTHON; check.py cannot run"
else
    run_cases
fi

echo
echo "RESULT: $PASS pass, $FAIL fail, $SKIPPED skip"
if [ $((PASS + FAIL)) -eq 0 ]; then
    echo "no case was graded: nothing was verified" >&2
    exit 1
fi
[ "$FAIL" -eq 0 ]
