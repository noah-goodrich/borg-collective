# Directive: Cap work in progress, then choose the tracker

*Filed: 2026-11-28 · Status: Proposed · Parent: none*

**tl;dr** — On 2026-11-28 borg-collective had 11 open PRs across three half-finished projects: agents open PRs in parallel, merges happen one at a time, and nothing stops new work from starting while old work waits. Enforce one in-flight directive and a cap on open agent PRs in the dispatch guard, run it for two weeks, and decide only then whether directives, epics and stories move to Jira or stay in GitHub's own issue hierarchy.

## Problem

Five measured facts and one observed one:

- **11 open PRs, 3 conflicting.** At triage on 2026-11-28: #548, #550, #551, #553 to #559 and #563. #548, #551 and #553 conflicted with main. The holiday push from 2026-11-25 merged 5 PRs (#539 to #543) and left those 11 open.
- **Three projects in flight at once.** The evals plan (#480, locked 2026-11-01) waits on 5 green PRs. Three loose fixes (#538, #552, #510) have no parent directive. lean-agent-waves (#559) was filed, and its AC1 built (#563), on 2026-11-27, the night the wave-cost incident behind it was measured.
- **One stop froze every stream.** The Queen's fleet-usage stop order on 2026-11-27 halted all work mid-flight (checkpoint `2026-11-27-232559-e414a4`), because every stream was open at the same time.
- **Merging is the bottleneck.** Each merge waits on a borg-verify and Noah's go, while building waits on nothing. Parallel PRs on shared files (`evals/ledger.json`, `.gitignore`, the `.stacks/` manifest) turn each merge into rebases for the rest.
- **State lives in five places:** `PROJECT_PLAN.md`, tracking issues (#480, #537), `.stacks/` manifests, checkpoints, and 30 files in `docs/plans/directives/` with no status field. Five directives about tracking itself (directive-state-deriver, viz-3, the PR stack stamper, board-chooser, stacked-pr-merge-readiness) all still sit in `directives/`, and #97 has been open since 2026-07-27.
- **Observed, unmeasured:** Jira works for Noah's employer work. Which part does the work (the hierarchy, the board, a team that reads it, or sprint scope) is unknown.

**Correction.** The 2026-08-20 communication program rejected GitHub Projects boards as a volunteered surface and deferred issues-as-mirror until the state deriver existed. The deriver never shipped, and tracking issues with sub-issues were adopted anyway (#480, #537). That decision happened in practice and was never recorded.

## Solution

Two parts. Part 2 starts after Part 1 has run for two weeks.

**Part 1: a work-in-progress cap the tooling enforces.**

- **One in-flight directive per repository.** After #551, `PROJECT_PLAN.md` links to exactly one directive. `borg start <slug>` refuses while another directive is in flight and names it. `borg start <slug> --park <current>` writes `*Parked: <date> · until <condition>*` into the current directive and proceeds. Filing a directive (writing it, opening its PR) stays free.
- **A cap on open agent PRs per repository** (non-draft; cap of 5, decided in Decisions). `hooks/borg-dispatch-guard.sh` already denies new dispatch near the usage cap. It gains a second check that denies a nanoprobe brief that would open a new PR once the cap is reached. Work on an existing PR (rebase, fix, re-pin), verifiers, scouts and researchers pass. It fails open on any `gh` error and has a kill switch.
- **Merge before start.** `borg next` ranks a green, verified PR above any new work. `borg link` shows the in-flight directive, parked directives with their until-condition, and open PRs against the cap.

**Part 2: a tracker decision made from Part 1's numbers.** One two-week trial of directive, epic and story on GitHub's native hierarchy: a directive is a tracking issue, its stories are sub-issues, PRs close stories, and `blockedBy` records order. `gh issue view --json` already exposes `parent`, `subIssues`, `blockedBy`, `blocking` and `issueType`, so `borg link` can derive status from them with no volunteered input. Jira and Linear are scored against the same numbers.

## Acceptance criteria

- [ ] **AC1:** `borg start` refuses a second in-flight directive and names the current one; `--park` writes the dated Parked line and proceeds. Verified by a bats test over a fixture repository.
- [ ] **AC2:** the dispatch guard denies a new-PR nanoprobe at the cap; allows existing-PR work, verifiers, scouts and researchers; and allows everything on a `gh` failure or with `BORG_WIP_CAP=0`. Verified by bats with recorded `gh` output.
- [ ] **AC3:** `borg link` shows the in-flight directive, parked directives and `open/cap`. Verified by a link fixture test.
- [ ] **AC4:** a before-and-after report in `docs/evidence/`: open agent PRs per day, PR age at merge, and conflicting PRs, for 2026-11-01 to 2026-11-28 against the two weeks after AC2 merges, computed from `gh pr list --json`.

## Non-Goals

- No tracker migration in Part 1. Nothing moves to Jira, Linear or a Projects board before AC4 reports.
- No GitHub Projects board. The 2026-08-20 rejection stands: a board is volunteered state.
- No cap on agents per wave or on spend; lean-agent-waves (#559) owns that.
- No change to who merges. Noah still gives each merge its go.
- No status back-fill for the 30 existing directive files; the directive-state deriver owns that.

## Alternatives Considered

- **Adopt Jira now.** Not yet. Moving 11 open PRs onto a better board leaves 11 open PRs. Jira also adds an API token and a second state store that Claude Code, Cortex and the work machine must all reach. Part 2 scores it against measured numbers.
- **Linear.** Same verdict as Jira, plus no parity with the employer side, which runs Jira.
- **Build the directive-state deriver first.** Partial yes. It is the read side of Part 2's GitHub option. Alone it shows the pile-up more clearly and does not stop it, and it has waited 100 days since filing.
- **Write the WIP rule into CLAUDE.md.** Rejected by #510's evidence: three rounds of instruction text did not make the model print a ledger, and a hook did. A rule the orchestrator can skip gets skipped during the next holiday push.
- **Cap agents per wave.** Rejected as the WIP lever. Agent count measures cost; open PRs measure what waits on Noah. Two agents that each leave a PR still fill the queue.

## Open research (before Part 2)

- Whether issue types work on a user-owned repository or only under an organization.
- Jira Cloud free-tier limits, and a Jira CLI that both Claude Code and Cortex can call.
- Whether the GitHub-for-Jira integration can move a Jira story's status from PR events alone, with no volunteered update.

## Decisions

> **Decided by Noah 2026-12-03 (PR #567):**

1. **PR cap: 5.** One sitting on 2026-11-27 merged 5 verified PRs. A stack's PRs count one each.
2. **Loose fixes count against the PR cap and not against the directive cap.** No fix needs to attach to the in-flight directive.
3. **Part 2 candidates: deferred, not decided.** Part 2 starts after Part 1 has run for two weeks, and the tracker choice (GitHub native hierarchy, Jira or Linear) is settled when AC4 reports.
