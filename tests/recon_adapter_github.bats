#!/usr/bin/env bats
# Executable coverage for lib/recon/adapters/recon-adapter-github.
#
# Before this file the adapter had NO executable test at all: cli_contract.bats greps the
# credential-stripping sed expression out of the source and runs that one line, which is valuable
# but tests a single regex, not the adapter. Everything else -- the Item contract, the degradation
# ladder, the exit-0-always guarantee, and the query the adapter actually builds -- was unverified.
#
# `gh` is mocked throughout. These tests must never touch the network: a suite that only passes on
# an authenticated machine with a working remote is not a suite.

load test_helper/setup

ADAPTER="${BATS_TEST_DIRNAME}/../lib/recon/adapters/recon-adapter-github"

setup() {
    setup_temp_dirs
    setup_mock_bin
    WORK="${BATS_TEST_TMPDIR}/work"
    mkdir -p "$WORK"
    QUERY_DUMP="${BATS_TEST_TMPDIR}/query.txt"
    export QUERY_DUMP
}

# Create a git repo with the given origin remote, and return nothing (path is derivable).
_repo_with_remote() {
    local name="$1" remote="$2"
    mkdir -p "$WORK/$name"
    git -C "$WORK/$name" init -q
    git -C "$WORK/$name" remote add origin "$remote"
}

_repositories_json() {
    local out="$WORK/projects.json" first=1
    printf '{' > "$out"
    local pair
    for pair in "$@"; do
        [ "$first" -eq 1 ] || printf ',' >> "$out"
        first=0
        printf '"%s":{"path":"%s/%s"}' "${pair}" "$WORK" "${pair}" >> "$out"
    done
    printf '}' >> "$out"
    printf '%s' "$out"
}

# Install a mock `gh` that records the query it was handed and replies with $1 (a JSON body),
# exiting with $2 (default 0).
_mock_gh() {
    local body="$1" rc="${2:-0}"
    printf '%s' "$body" > "${BATS_TEST_TMPDIR}/gh-body.json"
    cat > "$MOCK_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$QUERY_DUMP"
cat "$GH_BODY"
exit "$GH_RC"
EOF
    chmod +x "$MOCK_BIN/gh"
    export GH_BODY="${BATS_TEST_TMPDIR}/gh-body.json"
    export GH_RC="$rc"
}

_one_pr_body() {
    cat <<'JSON'
{"data":{"viewer":{"login":"me"},
"r0":{"pullRequests":{"nodes":[
 {"number":7,"title":"a normal change","state":"OPEN","isDraft":false,
  "updatedAt":"2026-08-20T10:00:00Z","url":"u","headRefName":"h","baseRefName":"main",
  "author":{"login":"me"}}]}}}}
JSON
}

# ── the contract ─────────────────────────────────────────────────────────────

@test "adapter: emits the Item contract with correctly-typed fields" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh "$(_one_pr_body)"
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    [ "$status" -eq 0 ]
    # bats CLOBBERS $output on every `run`, so the adapter's document must be parked in a file
    # before any assertion runs -- otherwise the second jq parses the FIRST jq's result string and
    # the assertion becomes accidentally meaningless.
    printf '%s' "$output" > "${BATS_TEST_TMPDIR}/doc.json"

    run jq -r '.items[0] | .ref + "|" + .state + "|" + .owner + "|" + .urgency' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "owner/alpha#7|open|you|this_week" ]

    # action_needed must be a JSON boolean, not a string -- the engine drops the item otherwise.
    run jq -r '.items[0].action_needed | type' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "boolean" ]

    # Every contract field present, and every one of them a string except action_needed.
    run jq -e '.items[0] | (.project and .source and .ref and .title and .state and .changed and .one_line)
               and (.owner | IN("you","agent","unknown")) and (.urgency | IN("now","this_week","fyi"))' \
        "${BATS_TEST_TMPDIR}/doc.json"
    [ "$status" -eq 0 ]
}

@test "adapter: urgency escalates to now on an urgent-looking title" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh "$(_one_pr_body | sed 's/a normal change/hotfix the broken thing/')"
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    run bash -c "printf '%s' '$output' | jq -r '.items[0].urgency'"
    [ "$output" = "now" ]
}

@test "adapter: a merged PR updated before the mark is filtered out" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh "$(_one_pr_body | sed -e 's/2026-08-20T10:00:00Z/2026-08-01T10:00:00Z/' -e 's/"OPEN"/"MERGED"/')"
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    run bash -c "printf '%s' '$output' | jq -r '.items | length'"
    [ "$output" = "0" ]
}

@test "adapter: owner is 'you' only when the author matches the batched viewer login" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh "$(_one_pr_body | sed 's/"login":"me"}}]/"login":"someone-else"}}]/')"
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    run bash -c "printf '%s' '$output' | jq -r '.items[0].owner'"
    [ "$output" = "unknown" ]
}

# ── the batched call ─────────────────────────────────────────────────────────

@test "adapter: sweeps N repositories in exactly ONE gh invocation" {
    # The whole point of the rewrite. The previous implementation issued one `gh pr list` per
    # repository plus a `gh auth status` and a `gh api user` prelude -- measured at 12.6s on a
    # 14-repository registry. A mock that counts invocations is the only thing that keeps it at one.
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _repo_with_remote beta "git@github.com:owner/beta.git"
    _repo_with_remote gamma "git@github.com:owner/gamma.git"
    printf '%s' "$(_one_pr_body)" > "${BATS_TEST_TMPDIR}/gh-body.json"
    cat > "$MOCK_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf 'x' >> "$GH_CALLS"
cat "$GH_BODY"
exit 0
EOF
    chmod +x "$MOCK_BIN/gh"
    export GH_BODY="${BATS_TEST_TMPDIR}/gh-body.json"
    export GH_CALLS="${BATS_TEST_TMPDIR}/gh-calls.txt"
    : > "$GH_CALLS"

    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha beta gamma)"
    [ "$status" -eq 0 ]

    run bash -c "wc -c < '$GH_CALLS' | tr -d ' '"
    [ "$output" = "1" ]
}

@test "adapter: the query carries one aliased node per repository and asks for viewer" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _repo_with_remote beta "git@github.com:owner/beta.git"
    _mock_gh "$(_one_pr_body)"
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha beta)"

    run cat "$QUERY_DUMP"
    [[ "$output" == *"viewer { login }"* ]] || false
    [[ "$output" == *'r0: repository(owner: "owner", name: "alpha")'* ]] || false
    [[ "$output" == *'r1: repository(owner: "owner", name: "beta")'* ]] || false
    # Recency ordering is what makes the 30-item cap mean "most recently updated".
    [[ "$output" == *"orderBy: {field: UPDATED_AT, direction: DESC}"* ]] || false
}

@test "adapter: a credentialed remote never reaches the GraphQL query" {
    _repo_with_remote alpha "https://x-access-token:gho_EXAMPLETOKEN123456789@github.com/owner/alpha.git"
    _mock_gh "$(_one_pr_body)"
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    [ "$status" -eq 0 ]

    run cat "$QUERY_DUMP"
    [[ "$output" != *"gho_"* ]] || false
    [[ "$output" == *'repository(owner: "owner", name: "alpha")'* ]] || false

    run bash -c "printf '%s' '$output' | grep -c 'gho_' || true"
    [ "$output" = "0" ]
}

@test "adapter: a remote with shell/GraphQL metacharacters is rejected, not escaped" {
    # Defence in depth behind the credential strip: owner/name are interpolated into a GraphQL
    # document, so anything outside GitHub's allowed character set must be dropped rather than
    # quoted. A rejected repo must not appear in the query and must not break the sweep.
    _repo_with_remote alpha 'https://github.com/ow"ner/al{pha.git'
    _mock_gh "$(_one_pr_body)"
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    [ "$status" -eq 0 ]
    # Nothing in scope resolved to a queryable repository, so the track reports itself SKIPPED rather
    # than as an empty answer. `skipped` is the flag that lets `borg link` tell "I looked and there
    # was nothing" from "I could not look" -- without it both are exit 0 with `items: []`.
    run bash -c "printf '%s' '$output' | jq -r '[.summary, (.skipped|tostring), (.items|length|tostring)] | @tsv'"
    [ "$output" = "$(printf 'no github repository in scope — nothing to sweep\ttrue\t0')" ]
}

# ── the degradation ladder: every path exits 0 with a structured object ──────

@test "adapter: gh exiting non-zero with usable data still yields a full sweep" {
    # THE BUG THIS PREVENTS: `gh api graphql` exits 1 whenever the response carries an errors[]
    # array -- even when `data` is fully populated for every other node. Verified live against a
    # batch containing one deleted PR. Treating exit status as truth would discard an entire good
    # sweep because one repository was renamed, and render the whole track failed.
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _repo_with_remote beta "git@github.com:owner/beta.git"
    _mock_gh '{"data":{"viewer":{"login":"me"},"r0":{"pullRequests":{"nodes":[{"number":7,"title":"t","state":"OPEN","isDraft":false,"updatedAt":"2026-08-20T10:00:00Z","url":"u","headRefName":"h","baseRefName":"main","author":{"login":"me"}}]}},"r1":null},"errors":[{"type":"NOT_FOUND"}]}' 1

    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha beta)"
    [ "$status" -eq 0 ]
    run bash -c "printf '%s' '$output' | jq -r '.items | length'"
    [ "$output" = "1" ]
}

@test "adapter: an offline or unauthenticated gh degrades to an explained empty track" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh "" 1
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    [ "$status" -eq 0 ]
    [[ "$output" == *"github track skipped"* ]] || false
    # AND IT SAYS SO IN A FIELD, not only in prose. Every emit_skip path exits 0 with a valid,
    # empty track, so `ok` stays true downstream; before `skipped` existed, an unauthenticated `gh`
    # produced a `borg link` document claiming a successful sweep with an empty warnings list and a
    # grid whose every state came from a hand-authored manifest field.
    run bash -c "printf '%s' '$output' | jq -r '[(.skipped|tostring), (.items|length|tostring)] | @tsv'"
    [ "$output" = "$(printf 'true\t0')" ]
}

@test "adapter: unparseable gh output degrades instead of emitting a raw dump" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh "this is not json" 0
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    [ "$status" -eq 0 ]
    run bash -c "printf '%s' '$output' | jq -e '.source == \"github\" and (.items | length) == 0'"
    [ "$status" -eq 0 ]
}

@test "adapter: missing gh, missing --since and missing --projects each skip cleanly" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    local repositories
    repositories="$(_repositories_json alpha)"

    # `PATH="/usr/bin:/bin"` is NOT a valid way to hide a binary -- it assumes gh lives outside
    # those two directories, which is true on macOS (Homebrew installs to /opt/homebrew/bin) and
    # FALSE on GitHub's ubuntu runner, where `gh` ships preinstalled at /usr/bin/gh. That restricted
    # PATH still finds it, so the adapter never takes the "gh not installed" branch and this
    # assertion failed on every ubuntu CI run. Instead, build a bin dir containing symlinks to ONLY
    # the binaries the adapter genuinely calls -- jq, git, grep, mktemp, sed (enumerated by reading
    # lib/recon/adapters/recon-adapter-github; NOT gh) -- and point PATH at exactly that. Deriving
    # the allowlist from the adapter's own source means a future adapter change that adds a binary
    # this list is missing fails LOUDLY (the adapter errors for the wrong reason) instead of the
    # test going green on a lie.
    local isolated="${BATS_TEST_TMPDIR}/no-gh-bin"
    mkdir -p "$isolated"
    local tool
    # `bash` is on this list even though the adapter never calls it directly: its shebang is
    # `#!/usr/bin/env bash`, and the kernel execs /usr/bin/env by its fixed shebang path (no PATH
    # search needed there), but env itself then has to find `bash` by searching THIS process's
    # PATH -- the isolated one we are constructing. Omit it and every invocation dies at exit 127
    # "command not found" before the adapter's own gh check ever runs, which is a pass for the
    # wrong reason (missed exactly by the first run of this fix, caught by `bats`'s BW01 warning).
    for tool in bash jq git grep mktemp sed; do
        ln -s "$(command -v "$tool")" "$isolated/$tool"
    done

    run env PATH="$isolated" "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$repositories"
    [ "$status" -eq 0 ]
    [[ "$output" == *"gh not installed"* ]] || false

    _mock_gh "$(_one_pr_body)"
    run "$ADAPTER" --projects "$repositories"
    [ "$status" -eq 0 ]
    [[ "$output" == *"no --since"* ]] || false

    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects /nonexistent/projects.json
    [ "$status" -eq 0 ]
    [[ "$output" == *"no projects file"* ]] || false
}

@test "adapter: a linked worktree is swept, a plain subdirectory is not" {
    # `[ -e "$PPATH/.git" ]`, not `[ -d ]`. A linked worktree's .git is a FILE containing
    # "gitdir: ...", and `git remote get-url origin` answers correctly inside one, so the old -d test
    # skipped every `drone feature` checkout -- reveal-data-consistency is one in the live registry.
    # Still a test and not nothing: `git remote get-url` run in a plain SUBDIRECTORY succeeds and
    # returns the PARENT's remote, so dropping the check would sweep a subdirectory under its
    # parent's slug. borg_core/manifest/shell.py:repository_slug carries the identical rule; the two
    # must never diverge or `link` and `recon` disagree about which repositories exist.
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    git -C "$WORK/alpha" commit -q --allow-empty -m root
    git -C "$WORK/alpha" worktree add -q -b feat "$WORK/alpha-feat"
    mkdir -p "$WORK/alpha/packages"

    [ -f "$WORK/alpha-feat/.git" ] || false
    printf '{"wt":{"path":"%s/alpha-feat"},"sub":{"path":"%s/alpha/packages"}}' "$WORK" "$WORK" \
        > "$WORK/projects.json"
    _mock_gh "$(_one_pr_body)"

    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$WORK/projects.json"
    [ "$status" -eq 0 ]
    [[ "$output" == *"swept 1 github repo(s)"* ]] || false
}

@test "adapter: a registry with no github repositories sweeps zero without calling gh" {
    mkdir -p "$WORK/nogit"
    printf '{"nogit":{"path":"%s/nogit"}}' "$WORK" > "$WORK/projects.json"
    cat > "$MOCK_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf 'called' >> "$GH_CALLS"
exit 0
EOF
    chmod +x "$MOCK_BIN/gh"
    export GH_CALLS="${BATS_TEST_TMPDIR}/gh-calls.txt"
    : > "$GH_CALLS"

    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$WORK/projects.json"
    [ "$status" -eq 0 ]
    run bash -c "printf '%s' '$output' | jq -r '[.summary, (.skipped|tostring)] | @tsv'"
    [ "$output" = "$(printf 'no github repository in scope — nothing to sweep\ttrue')" ]

    run bash -c "wc -c < '$GH_CALLS' | tr -d ' '"
    [ "$output" = "0" ]
}

# ── AC5: every open PR, whatever the since-mark, plus readiness fields ───────

_pr_json() {
    local num="$1" state="$2" updated="$3" extra="${4:-}"
    printf '{"number":%s,"title":"t%s","state":"%s","isDraft":false,"updatedAt":"%s","url":"u",' \
        "$num" "$num" "$state" "$updated"
    printf '"headRefName":"h","baseRefName":"main","author":{"login":"me"}%s}' "$extra"
}

_sweep_doc() {
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    [ "$status" -eq 0 ]
    printf '%s' "$output" > "${BATS_TEST_TMPDIR}/doc.json"
}

_open_body() {
    printf '{"data":{"viewer":{"login":"me"},"r0":{"pullRequests":{"nodes":[%s]},"openPrs":{"nodes":[%s]}}}}' "$1" "$2"
}

@test "adapter: an open PR last updated before the mark is present" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh "$(_open_body '' "$(_pr_json 394 OPEN 2026-06-01T10:00:00Z)")"
    _sweep_doc
    run jq -r '.items | map(.ref) | join(",")' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "owner/alpha#394" ]
}

@test "adapter: a merged PR before the mark is absent, and an open PR in both lists is not doubled" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    local merged open_old open_new
    merged="$(_pr_json 1 MERGED 2026-06-01T10:00:00Z)"
    open_old="$(_pr_json 2 OPEN 2026-06-01T10:00:00Z)"
    open_new="$(_pr_json 3 OPEN 2026-08-20T10:00:00Z)"
    _mock_gh "$(_open_body "$open_new,$merged" "$open_new,$open_old")"
    _sweep_doc
    run jq -r '.items | map(.ref) | sort | join(",")' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "owner/alpha#2,owner/alpha#3" ]
}

@test "adapter: checks maps statusCheckRollup state, and a missing rollup is none" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    local n=10 s nodes="" rollup
    for s in SUCCESS FAILURE ERROR PENDING EXPECTED; do
        rollup=",\"commits\":{\"nodes\":[{\"commit\":{\"statusCheckRollup\":{\"state\":\"$s\"}}}]}"
        nodes="$nodes$(_pr_json "$n" OPEN 2026-08-20T10:00:00Z "$rollup"),"
        n=$((n + 1))
    done
    rollup=',"commits":{"nodes":[{"commit":{"statusCheckRollup":null}}]}'
    nodes="$nodes$(_pr_json 20 OPEN 2026-08-20T10:00:00Z "$rollup"),"
    nodes="$nodes$(_pr_json 21 OPEN 2026-08-20T10:00:00Z)"
    _mock_gh "$(_open_body '' "$nodes")"
    _sweep_doc
    run jq -r '.items | sort_by(.ref | split("#")[1] | tonumber) | map(.checks) | join(",")' \
        "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "pass,fail,fail,pending,pending,none,none" ]
}

@test "adapter: draft, mergeable and review_decision pass through as GitHub reports them" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    local a b c d
    a="$(_pr_json 1 OPEN 2026-08-20T10:00:00Z ',"mergeable":"MERGEABLE","reviewDecision":"APPROVED"')"
    b="$(_pr_json 2 OPEN 2026-08-20T10:00:00Z ',"mergeable":"CONFLICTING","reviewDecision":"CHANGES_REQUESTED"')"
    c="$(_pr_json 3 OPEN 2026-08-20T10:00:00Z ',"mergeable":"UNKNOWN","reviewDecision":"REVIEW_REQUIRED"')"
    c="${c/\"isDraft\":false/\"isDraft\":true}"
    d="$(_pr_json 4 OPEN 2026-08-20T10:00:00Z ',"reviewDecision":null')"
    _mock_gh "$(_open_body '' "$a,$b,$c,$d")"
    _sweep_doc
    run jq -r '.items | sort_by(.ref | split("#")[1] | tonumber)
               | map([.draft, .mergeable, .review_decision] | map(tostring) | join("/")) | join(" ")' \
        "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "false/MERGEABLE/APPROVED false/CONFLICTING/CHANGES_REQUESTED true/UNKNOWN/REVIEW_REQUIRED false/UNKNOWN/null" ]
}

@test "adapter: parked is true only for an open PR carrying the parked label" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    local a b c
    a="$(_pr_json 1 OPEN 2026-08-20T10:00:00Z ',"labels":{"nodes":[{"name":"bug"},{"name":"parked"}]}')"
    b="$(_pr_json 2 OPEN 2026-08-20T10:00:00Z ',"labels":{"nodes":[{"name":"bug"}]}')"
    c="$(_pr_json 3 OPEN 2026-08-20T10:00:00Z)"
    _mock_gh "$(_open_body '' "$a,$b,$c")"
    _sweep_doc
    run jq -r '.items | sort_by(.ref | split("#")[1] | tonumber) | map(.parked | tostring) | join(" ")' \
        "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "true false false" ]
}

@test "adapter: the open-PR query asks GitHub for labels" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh "$(_open_body '' "$(_pr_json 1 OPEN 2026-08-20T10:00:00Z)")"
    _sweep_doc
    run cat "$QUERY_DUMP"
    [[ "$output" == *"labels(first: 20) { nodes { name } }"* ]]
}

@test "adapter: the PR url passes through on every item" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh "$(_open_body "" "$(_pr_json 5 OPEN 2026-08-20T10:00:00Z)")"
    _sweep_doc
    run jq -r ".items | map(.url) | join(\" \")" "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "u" ]
}

# ── chunked sweep: a large registry must not become one request GitHub times out ──

# A `gh` that answers per query. It finds every `rN: repository(owner: "o", name: "n")` alias in the
# query it was handed and returns one open PR per alias (number N+1), so any chunking of the registry
# yields the same item set. It saves each query to its own file under $GH_QUERIES. When the query
# names a repository listed in $GH_FAIL_ON it writes $GH_FAIL_MSG to stderr and answers nothing,
# like a request GitHub abandoned.
_mock_gh_per_query() {
    cat > "$MOCK_BIN/gh" <<'MOCK'
#!/usr/bin/env bash
q="$(mktemp "$GH_QUERIES/q.XXXXXX")"
printf '%s\n' "$*" > "$q"
if [ -n "${GH_FAIL_ON:-}" ] && grep -q "name: \"$GH_FAIL_ON\"" "$q"; then
    printf '%s\n' "${GH_FAIL_MSG:-boom}" >&2
    exit 1
fi
printf '{"data":{"viewer":{"login":"me"}'
for a in $(grep -o 'r[0-9]*: repository' "$q" | sed 's/: repository//'); do
    n="${a#r}"
    printf ',"%s":{"pullRequests":{"nodes":[{"number":%s,"title":"t","state":"OPEN","isDraft":false,"updatedAt":"2026-08-20T10:00:00Z","url":"u","headRefName":"h","baseRefName":"main","author":{"login":"me"}}]}}' "$a" "$((n + 1))"
done
printf '}}\n'
MOCK
    chmod +x "$MOCK_BIN/gh"
    export GH_QUERIES="${BATS_TEST_TMPDIR}/queries"
    mkdir -p "$GH_QUERIES"
}

_many_repositories() {
    local n="$1" i names=()
    for ((i = 0; i < n; i++)); do
        _repo_with_remote "repo$i" "git@github.com:owner/repo$i.git"
        names+=("repo$i")
    done
    _repositories_json "${names[@]}" > /dev/null
}

_doc_of() {
    printf '%s' "$output" > "${BATS_TEST_TMPDIR}/doc.json"
}

@test "adapter: a registry larger than the chunk size is split across several requests" {
    _many_repositories 5
    _mock_gh_per_query
    BORG_RECON_GITHUB_CHUNK=2 run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$WORK/projects.json"
    [ "$status" -eq 0 ]
    _doc_of

    run bash -c "ls '$GH_QUERIES' | wc -l | tr -d ' '"
    [ "$output" = "3" ]
    run bash -c "cat '$GH_QUERIES'/* | grep -o ': repository(' | wc -l | tr -d ' '"
    [ "$output" = "5" ]
    run jq -r '.items | length' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "5" ]
    run jq -r '.items | map(.ref) | sort | join(",")' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "owner/repo0#1,owner/repo1#2,owner/repo2#3,owner/repo3#4,owner/repo4#5" ]
}

@test "adapter: by default no single request carries more than the default chunk of repositories" {
    _many_repositories 30
    _mock_gh_per_query
    run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$WORK/projects.json"
    [ "$status" -eq 0 ]
    _doc_of
    run jq -r '.items | length' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "30" ]
    local f biggest=0 n calls=0
    for f in "$GH_QUERIES"/*; do
        n="$(grep -o ': repository(' "$f" | wc -l | tr -d ' ')"
        [ "$n" -gt "$biggest" ] && biggest="$n"
        calls=$((calls + 1))
    done
    [ "$calls" -eq 6 ]
    [ "$biggest" -le 5 ]
}

@test "adapter: a failed request surfaces gh's own error text, not a fixed guess" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh_per_query
    GH_FAIL_ON=alpha GH_FAIL_MSG='GraphQL: Resource limited: query timed out' \
        run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    [ "$status" -eq 0 ]
    _doc_of
    run jq -r '[.skipped, .summary] | @tsv' "${BATS_TEST_TMPDIR}/doc.json"
    [[ "$output" == true* ]] || false
    [[ "$output" == *"Resource limited: query timed out"* ]] || false
    [[ "$output" != *"unauthenticated, offline, or rate-limited"* ]] || false
}

@test "adapter: gh's error text is trimmed to one bounded line" {
    _repo_with_remote alpha "git@github.com:owner/alpha.git"
    _mock_gh_per_query
    local long
    long="$(printf 'x%.0s' {1..600})"
    GH_FAIL_ON=alpha GH_FAIL_MSG="$(printf 'line one\n\n   line two %s  ' "$long")" \
        run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$(_repositories_json alpha)"
    _doc_of
    run jq -r '.summary | length' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" -lt 400 ]
    run jq -r '.summary | contains("\n")' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "false" ]
    run jq -r '.summary | contains("line one")' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "true" ]
}

@test "adapter: one failed chunk keeps the other chunks' items and names what it covered" {
    _many_repositories 5
    _mock_gh_per_query
    BORG_RECON_GITHUB_CHUNK=2 GH_FAIL_ON=repo2 GH_FAIL_MSG='GraphQL: timeout' \
        run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$WORK/projects.json"
    [ "$status" -eq 0 ]
    _doc_of
    # repo2 shares its chunk with repo3, so both go missing; repo0, repo1 and repo4 survive.
    run jq -r '.items | map(.ref) | sort | join(",")' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "owner/repo0#1,owner/repo1#2,owner/repo4#5" ]
    run jq -r '.skipped // false | tostring' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "false" ]
    run jq -r '.summary' "${BATS_TEST_TMPDIR}/doc.json"
    [[ "$output" == *"owner/repo2"* ]] || false
    [[ "$output" == *"owner/repo3"* ]] || false
    [[ "$output" == *"GraphQL: timeout"* ]] || false
    [[ "$output" != *"owner/repo0"* ]] || false
}

# ── per-request watchdog: a hung gh call fails alone ─────────────────────────

@test "adapter: a hung request times out alone, keeps the other chunks, and leaves no process behind" {
    _many_repositories 5
    _mock_gh_per_query
    # The stub hangs (in a child, like a real network wait) only for the chunk naming repo2.
    cat > "$MOCK_BIN/gh" <<'MOCK'
#!/usr/bin/env bash
q="$(mktemp "$GH_QUERIES/q.XXXXXX")"
printf '%s\n' "$*" > "$q"
if grep -q 'name: "repo2"' "$q"; then
    sleep 31.17
    exit 0
fi
printf '{"data":{"viewer":{"login":"me"}'
for a in $(grep -o 'r[0-9]*: repository' "$q" | sed 's/: repository//'); do
    n="${a#r}"
    printf ',"%s":{"pullRequests":{"nodes":[{"number":%s,"title":"t","state":"OPEN","isDraft":false,"updatedAt":"2026-08-20T10:00:00Z","url":"u","headRefName":"h","baseRefName":"main","author":{"login":"me"}}]}}' "$a" "$((n + 1))"
done
printf '}}\n'
MOCK
    chmod +x "$MOCK_BIN/gh"

    local started=$SECONDS
    BORG_RECON_GITHUB_CHUNK=2 BORG_RECON_GITHUB_TIMEOUT=1 \
        run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$WORK/projects.json"
    local elapsed=$((SECONDS - started))
    [ "$status" -eq 0 ]
    [ "$elapsed" -le 6 ]
    _doc_of

    run jq -r '.items | map(.ref) | sort | join(",")' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "owner/repo0#1,owner/repo1#2,owner/repo4#5" ]
    run jq -r '.skipped // false | tostring' "${BATS_TEST_TMPDIR}/doc.json"
    [ "$output" = "false" ]
    run jq -r '.summary' "${BATS_TEST_TMPDIR}/doc.json"
    [[ "$output" == *"owner/repo2"* ]] || false
    [[ "$output" == *"owner/repo3"* ]] || false
    [[ "$output" == *"timed out after 1s"* ]] || false

    run pgrep -f "sleep 31.17"
    [ "$status" -ne 0 ]
}

@test "adapter: zero-padded knobs read as decimal and absurd values are clamped" {
    _many_repositories 60
    _mock_gh_per_query
    BORG_RECON_GITHUB_CHUNK=08 BORG_RECON_GITHUB_JOBS=09 BORG_RECON_GITHUB_TIMEOUT=08 \
        run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$WORK/projects.json"
    [ "$status" -eq 0 ]
    run bash -c "ls '$GH_QUERIES' | wc -l | tr -d ' '"
    [ "$output" = "8" ]

    rm -f "$GH_QUERIES"/q.*
    BORG_RECON_GITHUB_CHUNK=99999999999999999999999 BORG_RECON_GITHUB_JOBS=99999999999999999999999 \
        BORG_RECON_GITHUB_TIMEOUT=99999999999999999999999 \
        run "$ADAPTER" --since 2026-08-11T00:00:00Z --projects "$WORK/projects.json"
    [ "$status" -eq 0 ]
    local f biggest=0 n
    for f in "$GH_QUERIES"/*; do
        n="$(grep -o ': repository(' "$f" | wc -l | tr -d ' ')"
        [ "$n" -gt "$biggest" ] && biggest="$n"
    done
    [ "$biggest" -le 50 ]
    [ "$biggest" -ge 2 ]
}
