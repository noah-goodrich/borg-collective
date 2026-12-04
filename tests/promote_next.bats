#!/usr/bin/env bats
# Tests for lib/promote-next.sh — chained auto-promotion candidate-scan and next-slug logic
# backing skills/borg-assimilate Step 4c.
#
# Decision outcomes (see lib/promote-next.sh for the full contract):
#   NOOP          — zero top-level candidates
#   AUTO <slug>   — a resolved *Next:* pointer, or exactly one top-level candidate
#   ASK <n>       — two or more candidates and no resolved *Next:* signal

load test_helper/setup

LIB="${BATS_TEST_DIRNAME}/../lib/promote-next.sh"

setup() {
    setup_temp_dirs
    DIR="${BATS_TEST_TMPDIR}/directives"
    mkdir -p "$DIR"
}

# Write a top-level directive (no *Parent plan:* line).
# Args: <slug>
_mk_top_level() {
    local slug="$1"
    printf '# Directive: %s\n\nSome body text.\n' "$slug" > "$DIR/$slug.md"
}

# Write a child directive carrying a *Parent plan:* line pointing at a shipped plan slug.
# Args: <slug> <parent_slug>
_mk_child() {
    local slug="$1" parent="$2"
    printf '# Directive: %s\n\n*Parent plan: %s*\n' "$slug" "$parent" > "$DIR/$slug.md"
}

# Write a "shipped plan" file (stands in for the just-archived PROJECT_PLAN.md) carrying
# an optional *Next: <slug>* pointer.
# Args: <path> <next_slug or empty>
_mk_shipped() {
    local path="$1" next="$2"
    if [ -n "$next" ]; then
        printf '# Shipped Plan\n\n*Next: %s*\n' "$next" > "$path"
    else
        printf '# Shipped Plan\n\nNo pointer here.\n' > "$path"
    fi
}

@test "promote_next: zero top-level candidates -> NOOP" {
    _mk_child "orphan" "some-other-plan"

    run bash -c "source '$LIB'; _borg_promote_next_decide '$DIR'"

    [ "$status" -eq 0 ]
    [ "$output" = "NOOP" ]
}

@test "promote_next: exactly one candidate -> AUTO <slug>" {
    _mk_top_level "only-candidate"

    run bash -c "source '$LIB'; _borg_promote_next_decide '$DIR'"

    [ "$status" -eq 0 ]
    [ "$output" = "AUTO only-candidate" ]
}

@test "promote_next: two-plus candidates, no *Next:* signal -> ASK <n>" {
    _mk_top_level "candidate-a"
    _mk_top_level "candidate-b"
    _mk_top_level "candidate-c"

    run bash -c "source '$LIB'; _borg_promote_next_decide '$DIR'"

    [ "$status" -eq 0 ]
    [ "$output" = "ASK 3" ]
}

@test "promote_next: resolved *Next:* pointer wins over count even with two-plus raw candidates" {
    _mk_top_level "candidate-a"
    _mk_top_level "candidate-b"
    _mk_top_level "chained-next"
    SHIPPED="${BATS_TEST_TMPDIR}/shipped-plan.md"
    _mk_shipped "$SHIPPED" "chained-next"

    run bash -c "source '$LIB'; _borg_promote_next_decide '$DIR' '$SHIPPED'"

    [ "$status" -eq 0 ]
    [ "$output" = "AUTO chained-next" ]
}

@test "promote_next: dangling *Next:* pointer to a nonexistent slug falls through to the count branch, does not crash" {
    _mk_top_level "candidate-a"
    _mk_top_level "candidate-b"
    SHIPPED="${BATS_TEST_TMPDIR}/shipped-plan.md"
    _mk_shipped "$SHIPPED" "no-such-directive"

    run bash -c "source '$LIB'; _borg_promote_next_decide '$DIR' '$SHIPPED'"

    [ "$status" -eq 0 ]
    [ "$output" = "ASK 2" ]
}

@test "promote_next: dangling *Next:* pointer with exactly one real candidate falls through to AUTO on the candidate" {
    _mk_top_level "only-candidate"
    SHIPPED="${BATS_TEST_TMPDIR}/shipped-plan.md"
    _mk_shipped "$SHIPPED" "no-such-directive"

    run bash -c "source '$LIB'; _borg_promote_next_decide '$DIR' '$SHIPPED'"

    [ "$status" -eq 0 ]
    [ "$output" = "AUTO only-candidate" ]
}

@test "promote_next: missing directives directory -> NOOP, does not crash" {
    run bash -c "source '$LIB'; _borg_promote_next_decide '${BATS_TEST_TMPDIR}/does-not-exist'"

    [ "$status" -eq 0 ]
    [ "$output" = "NOOP" ]
}

@test "promote_next: shipped plan with no *Next:* line and one candidate -> AUTO <slug>" {
    _mk_top_level "only-candidate"
    SHIPPED="${BATS_TEST_TMPDIR}/shipped-plan.md"
    _mk_shipped "$SHIPPED" ""

    run bash -c "source '$LIB'; _borg_promote_next_decide '$DIR' '$SHIPPED'"

    [ "$status" -eq 0 ]
    [ "$output" = "AUTO only-candidate" ]
}

# ── Step 0.75: the child-directive gate ──────────────────────────────────────────────────────────
# These cover the defect measured 2026-09-15: Step 0.75 computed a slug from the objective prose,
# which cannot produce the hand-written archived filename, so the gate found 0 children where 9
# existed and was specified to proceed without comment. The slug is now DECLARED by
# PROJECT_PLAN.md's `- Plan-slug:` annotation (AC5.9, Ruling 1). Each behaviour is pinned in the
# firing direction AND the direction that proves it discriminates.

_mk_plan() {   # <path> <annotation-line-or-empty>
    if [ -n "$2" ]; then
        printf '# Project Plan\n*Established: 2026-08-24*\n\n%s\n\n## Objective\n\nMake borg link the single front door that answers from a clean read of derived fact.\n' "$2" > "$1"
    else
        printf '# Project Plan\n*Established: 2026-08-24*\n\n## Objective\n\nMake borg link the single front door that answers from a clean read of derived fact.\n' > "$1"
    fi
}

@test "step075: the slug is READ from the annotation, not computed from the objective" {
    local plan="${BATS_TEST_TMPDIR}/PROJECT_PLAN.md"
    _mk_plan "$plan" '- Plan-slug: `2026-08-24-one-front-door`'
    source "$LIB"
    run _borg_plan_declared_slug "$plan"
    [ "$status" -eq 0 ]
    [ "$output" = "2026-08-24-one-front-door" ]
    # The objective would compute to something else entirely; it is never consulted.
    [[ "$output" != *"make-borg-link"* ]] || false
}

@test "step075: the bare (backtick-free) annotation form is accepted too" {
    local plan="${BATS_TEST_TMPDIR}/PROJECT_PLAN.md"
    _mk_plan "$plan" '- Plan-slug: 2026-08-24-one-front-door'
    source "$LIB"
    run _borg_plan_declared_slug "$plan"
    [ "$status" -eq 0 ]
    [ "$output" = "2026-08-24-one-front-door" ]
}

@test "step075: a plan with no annotation FAILS LOUD instead of returning a guess" {
    local plan="${BATS_TEST_TMPDIR}/PROJECT_PLAN.md"
    _mk_plan "$plan" ""
    source "$LIB"
    run _borg_plan_declared_slug "$plan"
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "step075: an annotation present but valueless is a refusal, not an empty slug" {
    source "$LIB"
    local plan
    for body in '- Plan-slug:' '- Plan-slug: ' '- Plan-slug: ``'; do
        plan="${BATS_TEST_TMPDIR}/p.md"
        _mk_plan "$plan" "$body"
        run _borg_plan_declared_slug "$plan"
        [ "$status" -ne 0 ] || { echo "accepted a valueless annotation: [$body]"; false; }
        [ -z "$output" ]
    done
}

@test "step075: prose mentioning the annotation does not win over the annotation" {
    # PROJECT_PLAN.md carries an explanatory paragraph about `- Plan-slug:` right beside the
    # annotation, so an unanchored match is a live hazard, not a hypothetical. Verified by mutation:
    # dropping the `^-` anchor makes this return the whole sentence as the "slug".
    local plan="${BATS_TEST_TMPDIR}/PROJECT_PLAN.md"
    printf '# Project Plan\n\nThis plan explains that Plan-slug: is how the slug is declared.\n\n- Plan-slug: `the-real-slug`\n' > "$plan"
    source "$LIB"
    run _borg_plan_declared_slug "$plan"
    [ "$status" -eq 0 ]
    [ "$output" = "the-real-slug" ]
}

@test "step075: an empty slug is rc 2, never zero matches" {
    _mk_child child-a 2026-08-24-real-slug
    source "$LIB"
    run _borg_child_directives "$DIR" ""
    [ "$status" -eq 2 ]
    [ -z "$output" ]
    # Discriminates: the same directory WITH the slug finds the child.
    run _borg_child_directives "$DIR" 2026-08-24-real-slug
    [ "$status" -eq 0 ]
    [[ "$output" == *"child-a.md"* ]] || false
}

@test "step075: only directives parented to THIS slug are returned" {
    _mk_child mine   2026-08-24-real-slug
    _mk_child theirs 2026-01-01-other-plan
    _mk_top_level unparented
    source "$LIB"
    run _borg_child_directives "$DIR" 2026-08-24-real-slug
    [ "$status" -eq 0 ]
    [[ "$output" == *"mine.md"* ]] || false
    [[ "$output" != *"theirs.md"* ]] || false
    [[ "$output" != *"unparented.md"* ]] || false
}

@test "step075: a symlinked directives dir still lists its children" {
    _mk_child child-a 2026-08-24-real-slug
    ln -s "$DIR" "${BATS_TEST_TMPDIR}/linked"
    source "$LIB"
    run _borg_child_directives "${BATS_TEST_TMPDIR}/linked" 2026-08-24-real-slug
    [ "$status" -eq 0 ]
    [[ "$output" == *"child-a.md"* ]] || false
}

@test "step075: a slug that is a PREFIX of another does not match it" {
    # `2026-08-24-front` must not match `*Parent plan: 2026-08-24-front-door*`.
    _mk_child longer 2026-08-24-front-door
    source "$LIB"
    run _borg_child_directives "$DIR" 2026-08-24-front
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "step075: a missing directives dir is zero children, not an error" {
    source "$LIB"
    run _borg_child_directives "${BATS_TEST_TMPDIR}/absent" 2026-08-24-real-slug
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "step075: an EMPTY-but-existing directives dir is zero children, not a fatal glob" {
    command -v zsh >/dev/null || skip "zsh not installed"
    # `[ -d ]` covers a MISSING directory; a directory that exists and holds no `.md` made the
    # earlier glob loop die under zsh NOMATCH with `no matches found`. Only zsh shows it — bash
    # leaves the literal and the `-f` test rejected it.
    mkdir -p "${BATS_TEST_TMPDIR}/empty"
    run zsh -c "emulate -L zsh; set -e; source '$LIB'; _borg_child_directives '${BATS_TEST_TMPDIR}/empty' a-slug"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "step075: the missing-dir guard survives zsh NOMATCH (pins what bash cannot)" {
    command -v zsh >/dev/null || skip "zsh not installed"
    # Under zsh an unmatched glob is FATAL, so this is the only interpreter in which deleting
    # `[ -d "$dir" ] || return 0` is observable. Verified by mutation: removing that line makes
    # this case fail with `no matches found` while all bash cases stay green.
    run zsh -c "emulate -L zsh; set -e; source '$LIB'; _borg_child_directives '${BATS_TEST_TMPDIR}/absent' a-slug"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "step075: the gate fires on THIS repository, cross-checked against an independent count" {
    # AC3 of the 2026-09-15 directive asks that the gate be proven on the live tree. It names nine
    # files; this asserts non-empty and agreement with a SEPARATE grep instead of pinning 9, because
    # a hard count goes red the next time any directive is filed or resolved -- the number is a fact
    # about the repo's backlog, not about this code.
    local root="${BATS_TEST_DIRNAME}/.."
    source "$LIB"
    local slug
    slug=$(_borg_plan_declared_slug "$root/PROJECT_PLAN.md") || skip "no active PROJECT_PLAN.md"
    local via_helper via_grep
    via_helper=$(_borg_child_directives "$root/docs/plans/directives" "$slug" | wc -l | tr -d ' ')
    via_grep=$(grep -lF "*Parent plan: ${slug}*" "$root"/docs/plans/directives/*.md 2>/dev/null | wc -l | tr -d ' ')
    # ZERO IS A LEGITIMATE ANSWER ON A SHIP-READY TREE, and this case used to forbid it. Between
    # "every child directive resolved" and "PROJECT_PLAN.md archived" the live count is 0 by
    # design -- that window is what Step 0.75 exists to reach -- and asserting `-gt 0` here made the
    # suite red at the exact moment the gate had done its job (measured 2026-09-23 with ten children
    # resolved for the One Front Door plan). The FIRING direction is carried by the planted-child cases
    # above; this case's job is the cross-check, so it asserts agreement, and names a zero so a reader
    # can tell "ready to ship" from "the helper went blind" by looking at the grep column.
    [ "$via_helper" -eq "$via_grep" ] || { echo "helper=$via_helper grep=$via_grep"; false; }
    if [ "$via_grep" -eq 0 ]; then
        echo "no children on the live tree (grep agrees): the plan is ready for Step 0.75 to pass"
    fi
}

# ── #551: PROJECT_PLAN.md links to the in-flight directive, which now STAYS in directives/ ───────────────
# Before #551 `borg start` moved it out, so no scanner could see it. Now every scanner can.

PLAN_LIB="${BATS_TEST_DIRNAME}/../lib/plan-resolve.sh"

_mk_inflight_repo() {
    ROOT="${BATS_TEST_TMPDIR}/repo"
    DIR="$ROOT/docs/plans/directives"
    mkdir -p "$DIR"
    printf '# Directive: inflight\n\n- Plan-slug: `inflight`\n' > "$DIR/inflight.md"
    ln -s docs/plans/directives/inflight.md "$ROOT/PROJECT_PLAN.md"
}

@test "step4c: the in-flight directive is not a candidate beside a real pending one" {
    _mk_inflight_repo
    _mk_top_level pending
    run bash -c "source '$PLAN_LIB'; source '$LIB'; _borg_promote_next_candidates '$DIR'"
    [ "$status" -eq 0 ]
    [ "$output" = "pending" ]
}

@test "step4c: decide is AUTO on the real pending directive, never on the in-flight one" {
    _mk_inflight_repo
    _mk_top_level pending
    run bash -c "source '$PLAN_LIB'; source '$LIB'; _borg_promote_next_decide '$DIR'"
    [ "$output" = "AUTO pending" ]
}

@test "step4c: the in-flight directive alone is NOOP, not an AUTO onto itself" {
    _mk_inflight_repo
    run bash -c "source '$PLAN_LIB'; source '$LIB'; _borg_promote_next_decide '$DIR'"
    [ "$output" = "NOOP" ]
}

@test "step4c: a *Next:* pointer at the in-flight directive is ignored like a dangling one" {
    _mk_inflight_repo
    _mk_top_level pending
    _mk_top_level other
    _mk_shipped "${BATS_TEST_TMPDIR}/shipped.md" "inflight"
    run bash -c "source '$PLAN_LIB'; source '$LIB'; _borg_promote_next_decide '$DIR' '${BATS_TEST_TMPDIR}/shipped.md'"
    [ "$output" = "ASK 2" ]
}

@test "step4c: the relative skill form (docs/plans/directives from the root) excludes it too" {
    _mk_inflight_repo
    _mk_top_level pending
    run bash -c "cd '$ROOT'; source '$PLAN_LIB'; source '$LIB'; \
        _borg_promote_next_candidates docs/plans/directives"
    [ "$output" = "pending" ]
}

@test "step4c: without plan-resolve loaded, behaviour is the pre-#551 scan (no crash)" {
    _mk_inflight_repo
    _mk_top_level pending
    run env HOME="${BATS_TEST_TMPDIR}/nohome" bash -c "source '$LIB'; _borg_promote_next_candidates '$DIR'"
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" | grep -qx pending
}

@test "step4c: a link into assimilated/ (archival done) excludes nothing, the archived file is not in directives/" {
    _mk_inflight_repo
    _mk_top_level pending
    mkdir -p "$ROOT/docs/plans/assimilated"
    mv "$DIR/inflight.md" "$ROOT/docs/plans/assimilated/inflight.md"
    ln -sfn docs/plans/assimilated/inflight.md "$ROOT/PROJECT_PLAN.md"
    run bash -c "source '$PLAN_LIB'; source '$LIB'; _borg_promote_next_decide '$DIR'"
    [ "$output" = "AUTO pending" ]
}

@test "step075: LEFT ALONE on purpose: children of the plan are found with the in-flight directive linked beside them" {
    _mk_inflight_repo
    _mk_child real-child inflight
    _mk_child other-child someone-else
    run bash -c "source '$PLAN_LIB'; source '$LIB'; _borg_child_directives '$DIR' inflight"
    [ "$status" -eq 0 ]
    [ "$output" = "$DIR/real-child.md" ]
}

@test "step075: an in-flight directive that is itself a child of another plan is never reported as its own child" {
    _mk_inflight_repo
    printf '# Directive: inflight\n\n*Parent plan: parent-plan*\n- Plan-slug: `inflight`\n' > "$DIR/inflight.md"
    run bash -c "source '$PLAN_LIB'; source '$LIB'; _borg_child_directives '$DIR' inflight"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# ── #551 round 2: Step 4c reads the shipped plan's *Next:* pointer through the re-pointed link ──────────

@test "step4c: a *Next:* pointer is AUTO with two candidates when the shipped plan is passed (the skill's command)" {
    _mk_inflight_repo
    _mk_top_level pending
    _mk_top_level other
    mkdir -p "$ROOT/docs/plans/assimilated"
    mv "$DIR/inflight.md" "$ROOT/docs/plans/assimilated/inflight.md"
    printf '*Next: pending*\n' >> "$ROOT/docs/plans/assimilated/inflight.md"
    ln -sfn docs/plans/assimilated/inflight.md "$ROOT/PROJECT_PLAN.md"
    run bash -c "cd '$ROOT'; source '$PLAN_LIB'; source '$LIB'; \
        _borg_promote_next_decide docs/plans/directives PROJECT_PLAN.md"
    [ "$output" = "AUTO pending" ]
    run bash -c "cd '$ROOT'; source '$PLAN_LIB'; source '$LIB'; _borg_promote_next_decide docs/plans/directives"
    [ "$output" = "ASK 2" ]
}

# ── #551 round 2: the final step removes the main checkout's link too ───────────────────────────────────

_mk_main_and_worktree() {
    MAIN="${BATS_TEST_TMPDIR}/main"
    WT="${BATS_TEST_TMPDIR}/linked"
    mkdir -p "$MAIN/docs/plans/directives"
    git -C "$MAIN" init -q
    printf '# Shipped\n' > "$MAIN/docs/plans/directives/shipped.md"
    printf '# Next\n' > "$MAIN/docs/plans/directives/next.md"
    git -C "$MAIN" add -A
    git -C "$MAIN" -c user.email=t@example.com -c user.name=t commit -q -m init
    git -C "$MAIN" worktree add -q "$WT" -b feature
    ln -s docs/plans/directives/shipped.md "$MAIN/PROJECT_PLAN.md"
    ln -s docs/plans/directives/shipped.md "$WT/PROJECT_PLAN.md"
}

@test "unlink: from a linked worktree, the main checkout's link to the shipped plan goes too" {
    _mk_main_and_worktree
    mkdir -p "$WT/docs/plans/assimilated"
    git -C "$WT" mv docs/plans/directives/shipped.md docs/plans/assimilated/shipped.md
    ln -sfn docs/plans/assimilated/shipped.md "$WT/PROJECT_PLAN.md"

    run bash -c "source '$LIB'; _borg_plan_unlink_shipped '$WT' shipped"

    [ "$status" -eq 0 ]
    [ ! -L "$WT/PROJECT_PLAN.md" ]
    [ ! -L "$MAIN/PROJECT_PLAN.md" ]
}

@test "unlink: the next plan's link, here or in the main checkout, is never removed" {
    _mk_main_and_worktree
    ln -sfn docs/plans/directives/next.md "$WT/PROJECT_PLAN.md"
    ln -sfn docs/plans/directives/next.md "$MAIN/PROJECT_PLAN.md"

    run bash -c "source '$LIB'; _borg_plan_unlink_shipped '$WT' shipped"

    [ "$status" -eq 0 ]
    [ "$(readlink "$WT/PROJECT_PLAN.md")" = "docs/plans/directives/next.md" ]
    [ "$(readlink "$MAIN/PROJECT_PLAN.md")" = "docs/plans/directives/next.md" ]
}

@test "unlink: run in the main checkout it removes its own link once, and keeps the worktree's other link" {
    _mk_main_and_worktree
    ln -sfn docs/plans/directives/next.md "$WT/PROJECT_PLAN.md"

    run bash -c "source '$LIB'; _borg_plan_unlink_shipped '$MAIN' shipped"

    [ "$status" -eq 0 ]
    [ ! -L "$MAIN/PROJECT_PLAN.md" ]
    [ "$(readlink "$WT/PROJECT_PLAN.md")" = "docs/plans/directives/next.md" ]
    [ "$(printf '%s\n' "$output" | grep -c '^removed ')" -eq 1 ]
}

@test "unlink: a missing slug is refused and removes nothing" {
    _mk_main_and_worktree
    run bash -c "source '$LIB'; _borg_plan_unlink_shipped '$WT' ''"
    [ "$status" -eq 2 ]
    [ -L "$MAIN/PROJECT_PLAN.md" ]
}
