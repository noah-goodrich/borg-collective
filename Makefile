.PHONY: clean test test-bats lint lint-sh lint-bats lint-py format test-viz lint-viz format-viz \
        eval eval-live eval-changed eval-live-changed

# TWO Python surfaces, deliberately separate — do not merge them.
#
#   test / lint / format          -> borg_core/   (python-core-and-toolchain, Part 3)
#   test-viz / lint-viz / format-viz -> merge-tree/ (the viz/infoviz program)
#
# The split is intentional: borg_core/ is the CLI core being migrated from zsh and is held to a 90%
# coverage floor and clean-architecture enforcement; merge-tree/ is the infoviz renderer program with
# a different shape (no layered domain/usecase split to enforce) and its own coverage reality.
#
# But "out of scope" had turned into "ungated". merge-tree/ carried 124 passing tests written by the
# directive's Part 2 -- curate.py at 99%, render_graph.py at 88% (both since retired) -- and
# `testpaths = ["borg_core"]` meant pytest never collected them, so no gate ran them and nothing would
# have caught a regression. These targets close that without dragging merge-tree into borg_core's rules.
# The browser board was retired 2026-10-12 and programs.py was retired into borg_core/manifest (AC7); the
# survivor is the chain coordinator, gated by test_coordinator and test_s4_manifests.
#
# borg_core/ doesn't exist until Part 3's first commit -- test/lint no-op gracefully (not a failure)
# until then, same as pytest legitimately collecting zero tests.

clean:
	rm -rf dist/
	rm -rf build/
	rm -rf *.egg-info
	find . -name "__pycache__" -type d -exec rm -rf {} +
	find . -name "*.pyc" -delete
	rm -f .coverage
	rm -f coverage.xml

test:
	@if [ -d borg_core ]; then \
		set -e; \
		coverage run -m pytest || test $$? -eq 5; \
		coverage report -m --fail-under=90; \
	else \
		echo "borg_core/ does not exist yet (Part 3 not started) -- nothing to test"; \
	fi

# The bats suite, with stdin CLOSED. A mock that drains stdin (`cat >/dev/null`) blocks forever on an
# inherited stdin that never reaches EOF — 44 minutes on 2026-09-18 from a background runner. The
# mocks now read with a timeout, but `< /dev/null` is the belt to that suspender: no caller should
# have to remember it. CI's `bats tests/*.bats` gets /dev/null from the runner already.
#
# bats runs under the first `bash` on PATH. macOS ships bash 3.2, where a failing non-final `[[ ]]` does not fail a
# test (#576); CI's ubuntu runner has bash 5. So prefer a bash >= 5 when one is installed (BATS_BASH_CANDIDATES, first
# match wins; Homebrew's is the usual one), by putting a `bash` symlink to it first on PATH for this run only. With
# none installed, fall back to the PATH bash and say so in one line: that run is weaker than CI's, and `make lint-bats`
# is what keeps the tests honest there.
BATS_BASH_CANDIDATES ?= $(shell command -v bash) /opt/homebrew/bin/bash /usr/local/bin/bash

test-bats:
	@b=""; \
	for c in $(BATS_BASH_CANDIDATES); do \
		[ -x "$$c" ] || continue; \
		v="$$("$$c" -c 'echo $${BASH_VERSINFO[0]}' 2> /dev/null)"; \
		if [ "$${v:-0}" -ge 5 ] 2> /dev/null; then b="$$c"; break; fi; \
	done; \
	if [ -n "$$b" ]; then \
		d="$$(mktemp -d)"; trap 'rm -rf "$$d"' EXIT; ln -s "$$b" "$$d/bash"; \
		PATH="$$d:$$PATH" bats tests/*.bats < /dev/null; \
	else \
		echo "test-bats: no bash 5 found; running under bash $$(bash -c 'echo $$BASH_VERSION'), weaker than CI (brew install bash)" >&2; \
		bats tests/*.bats < /dev/null; \
	fi

# A non-final bare `[[ ]]` in a bats test cannot fail it under bash 3.2 (#576). scripts/lint-bats.sh names each one.
# CI's lint job runs this too. No allowlist: fix the line (`[ ]`, `grep -q`, or `[[ ... ]] || false`).
lint-bats:
	@sh scripts/lint-bats.sh tests/*.bats

# The shellcheck COMMAND is defined once, here: CI's lint job runs `make lint-sh` and `make lint` runs it too
# (PR 551 was red for 9 heads while every local run said clean). The shellcheck VERSION is not shared: CI gets
# apt's, a laptop gets brew's, and the two can disagree on a new warning. shellcheck cannot read .zsh, so only
# the portable sh is checked.
# shellcheck missing is a FAILURE, not a skip: `make lint` has to cover what CI's lint job covers.
lint-sh:
	@command -v shellcheck > /dev/null 2>&1 || { echo "shellcheck is not installed: brew install shellcheck" >&2; exit 1; }
	shellcheck hooks/*.sh lib/*.sh evals/*/run.sh scripts/release-gate.sh

# Both halves always run, so a shellcheck warning never hides the ruff, mypy and pylint results (CI splits them into
# two jobs for the same reason); the target exits non-zero if either half failed.
lint:
	@rc=0; \
	$(MAKE) --no-print-directory lint-sh || rc=1; \
	$(MAKE) --no-print-directory lint-bats || rc=1; \
	$(MAKE) --no-print-directory lint-py || rc=1; \
	exit $$rc

lint-py:
	@if [ -d borg_core ]; then \
		set -e; \
		ruff check borg_core/; \
		mypy borg_core/; \
		if python3 -c "import clean_architecture_linter" > /dev/null 2>&1; then \
			pylint --load-plugins=clean_architecture_linter borg_core/; \
		else \
			echo "pylint-clean-architecture not installed; falling back to plain pylint"; \
			pylint borg_core/; \
		fi; \
	else \
		echo "borg_core/ does not exist yet (Part 3 not started) -- nothing to lint"; \
	fi

format:
	@if [ -d borg_core ]; then \
		ruff format borg_core/; \
	else \
		echo "borg_core/ does not exist yet (Part 3 not started) -- nothing to format"; \
	fi

# ── viz/infoviz program (merge-tree/) ────────────────────────────────────────────────────────────
# Separate coverage floor from borg_core's 90%, set on the modules that are actually live.

# THE INCLUDE LIST IS ASSERTED TO EXIST BEFORE IT IS USED, and that guard is the whole point of the
# VIZ_COVERED variable. `coverage report --include=` SILENTLY IGNORES a pattern that matches nothing:
# measured, `--include="a.py,ghost.py"` on a tree holding only a.py reports a.py at 100% and prints a
# healthy TOTAL, with no warning and exit 0. So deleting a module named here shrinks the gate by one
# module and the number goes UP. `2026-08-31-retire-merge-tree-programs-into-borg-core` names
# this as one of four traps that "ship green", and it is the one that disarms the gate measuring the
# very code that retirement moves. A missing module is now a loud failure instead.
VIZ_COVERED = merge-tree/coordinator.py

test-viz:
	@if [ -d merge-tree ]; then \
		set -e; \
		for f in $(VIZ_COVERED); do \
			[ -f "$$f" ] || { echo "coverage gate names a module that does not exist: $$f"; \
				echo "  coverage would IGNORE it silently and shrink the gate. Update VIZ_COVERED deliberately."; \
				exit 1; }; \
		done; \
		for f in merge-tree/*.py; do \
			case "$$f" in */test_*.py) continue ;; esac; \
			case " $(VIZ_COVERED) " in *" $$f "*) ;; \
				*) echo "merge-tree module is not named in VIZ_COVERED: $$f"; \
					echo "  the gate would not measure it. Add it to VIZ_COVERED, or move it out of merge-tree/."; \
					exit 1 ;; \
			esac; \
		done; \
		coverage run --source=merge-tree -m pytest merge-tree/ || test $$? -eq 5; \
		coverage report -m --include='$(shell echo $(VIZ_COVERED) | tr " " ",")' --fail-under=85; \
	else \
		echo "merge-tree/ not present -- nothing to test"; \
	fi

lint-viz:
	@if [ -d merge-tree ]; then \
		set -e; \
		ruff check merge-tree/; \
	else \
		echo "merge-tree/ not present -- nothing to lint"; \
	fi

format-viz:
	@if [ -d merge-tree ]; then \
		ruff format merge-tree/; \
	else \
		echo "merge-tree/ not present -- nothing to format"; \
	fi

# ── AC6: the eval harness ────────────────────────────────────────────────────────────────────────
# `make eval` IS THE SAFE ONE, AND SAFE NOW MEANS OFFLINE RATHER THAN MERELY MODEL-FREE. It forwards
# both --skip-model and --skip-network, so it runs only the cases that need neither a headless model
# run nor the wire. The full sweep, which needs an authenticated `gh`, is opt-in as
# `make eval-live`, which clears EVAL_ARGS as it always did. That way round is deliberate: the
# target a CI clause names must not be the one that reaches the network, or CI acquires a network
# dependency by default and the offline guarantee becomes a matter of remembering a flag.
#
# `make eval-live` NO LONGER SPENDS MONEY IN THIS REPOSITORY, as of AC6 decision (9): the only cases
# that called a model were E4/E5 and they relocated to claude-plugins, so `--skip-model` is accepted
# here and skips nothing. It is still forwarded, because EVAL_ARGS goes to every harness the glob
# selects and the harnesses' unknown-flag arms exit 2 — a shared flag vocabulary costs one inert
# branch and saves the default from being per-harness. The money-spending sweep now lives beside the
# surface it grades, and CI there excludes it by the same rule that excludes evals/generate.
#
# --skip-network IS THE HALF THAT WAS MISSING, and its absence made the sentence above false of the
# very target it describes. --skip-model alone still left E2 shelling one `gh pr view` per declared
# ref and E3 fanning `borg recon` over the github adapter, so with `gh` authenticated and the wire
# down `make eval` exited non-zero and named three manifest rows as unresolved — a transport failure
# reported as a data defect, which is the conflation E2's own comment forbids for the 401 case. The
# safe/live split is therefore offline-vs-everything; "model-free" was never the property the CI
# clause needed.
#
# AC6's verify clause named `make eval --skip-model`, which exits 2 whatever this file contains:
# make's getopt consumes any leading-dash word anywhere in argv before a goal is built, so the word
# never reaches a recipe. A make VARIABLE is the only form that does. EVAL_ARGS stays as the
# extension point because each harness takes its own flags.
#
# The loop AGGREGATES rather than aborting. Every harness runs, failures are recorded, and the
# target exits non-zero at the end -- `set -e` would report only the first failing harness, which
# is the same argument that keeps run.sh on PASS/FAIL counters instead of `set -e`.
#
# `found`, not `[ -d evals ]`: the guard has to be on the GLOB. With no nullglob, a directory that
# exists but holds no run.sh passes a directory test and then hands the literal pattern to bash.
#
# THE SELECTION FLOOR: `found` at 0 is a FAILURE, not a no-op. This recipe used to print "nothing to
# eval" and then run `test "$failed" -eq 0`, so a tree where the glob selected no harness reported
# exactly the shape of a tree whose every harness ran and found nothing wrong. That is the recorded
# reason AC6's "deterministic cases green in CI" sat at zero members across three checkpoints with
# nobody noticing -- there is no reading of green that means "selected nothing", and a target whose
# entire job is to run the harnesses has failed at that job when it runs none. The reason goes to
# STDERR, where whoever is reading a red gate's log will find it, and it sets `failed` rather than
# exiting, so the aggregate-don't-abort design above governs this failure like any other. The other
# floor -- a harness that WAS selected, ran, and executed no case -- deliberately is not here:
# run.sh owns it, on the usual principle that the artifact implementing a command owns its
# invariant.
#
# EVAL_ARGS IS VALIDATED BEFORE IT IS FORWARDED, because a documented extension point must not also
# be a channel for a green run that ran nothing. Two rejections, both word-by-word over the value.
# ("Forwarded", not "spliced": splicing is precisely what this recipe stopped doing, for the reason
# the environment paragraph below gives.)
#
# `-h` and `--help` AS WHOLE WORDS. The harness's own flag loop honours them: it prints usage and
# exits 0 before a single counter increments or any execution floor runs, so `make eval
# EVAL_ARGS=--help` reported SUCCESS for a run that verified nothing -- the same fact the selection
# floor below exists to catch, arriving through the front door instead of through an empty glob.
# Matched as whole words and never as a substring, or a future `--with-hooks` would be refused for
# containing an `h` sequence nobody meant to type.
#
# ANY WORD CONTAINING A SHELL METACHARACTER. Unquoted word splitting is how one variable carries
# several flags, so the expansion cannot simply be quoted -- that would make EVAL_ARGS a single
# argument and break the multi-flag default above. A `;` in the value therefore used to terminate
# `bash "$r" ...` and detach the harness's exit status from `|| failed=1`, leaving `failed` a report
# on whatever ran last.
#
# THE VALUE REACHES THE RECIPE THROUGH THE ENVIRONMENT (`export EVAL_ARGS`, read as `$$EVAL_ARGS`)
# AND NOT AS SPLICED RECIPE TEXT, which is what makes the check above reachable at all. With
# `$(EVAL_ARGS)` written into the recipe, make substitutes before /bin/sh parses, so a value holding
# a `;` broke the VALIDATOR'S OWN `for` statement: `make eval EVAL_ARGS='--bogus; true'` died on a
# shell syntax error before any word was inspected, non-zero but unnamed, which is precisely the
# "green run that ran nothing" shape one layer up. Measured on this change, not theorised. Through
# the environment the value is data the whole way: word splitting still yields the several flags,
# a metacharacter is an ordinary character inside a word, and the rejection can name it.
#
# WHAT THE `$` REJECTION DOES NOT COVER, because nothing in a recipe can: make expands `$(...)` and
# `${...}` in a command-line assignment while parsing it, long before this recipe exists, so
# `make eval EVAL_ARGS='--x$(id)'` arrives here already collapsed to `--x` (an undefined make
# variable, hence empty). The check therefore governs a `$` that SURVIVES to the shell, not make's
# own expansion. That is safe rather than merely unreachable: the collapsed word is not a flag the
# harness knows, so run.sh's own `*) unknown flag` arm exits 2 and the run is red -- measured. The
# failure mode this whole block exists to prevent is a GREEN run that ran nothing, and make's
# expansion cannot produce one.
EVAL_ARGS ?= --skip-model --skip-network
export EVAL_ARGS

eval:
	@bad_arg=''; \
	for a in $$EVAL_ARGS; do \
		case "$$a" in \
			-h|--help) \
				bad_arg="$$a exits the harness before its counters and floors run";; \
			*';'*|*'&'*|*'|'*|*'`'*|*'$$'*|*'('*|*')'*|*'<'*|*'>'*|*'"'*|*"'"*|*'\'*) \
				bad_arg="$$a contains a shell metacharacter";; \
		esac; \
	done; \
	if [ -n "$$bad_arg" ]; then \
		echo "refusing EVAL_ARGS: $$bad_arg" >&2; \
		exit 1; \
	fi; \
	failed=0; found=0; \
	if [ -n "$$EVAL_ONLY" ]; then \
		harnesses=''; \
		for d in $$EVAL_ONLY; do harnesses="$$harnesses $$d/run.sh"; done; \
	else \
		harnesses='evals/*/run.sh'; \
	fi; \
	for r in $$harnesses; do \
		if [ ! -e "$$r" ]; then \
			[ -z "$$EVAL_ONLY" ] || { echo "selected harness missing: $$r" >&2; failed=1; }; \
			continue; \
		fi; \
		found=1; \
		echo "== $$r $$EVAL_ARGS"; \
		bash "$$r" $$EVAL_ARGS || failed=1; \
	done; \
	if [ "$$found" -eq 0 ]; then \
		echo "no evals/*/run.sh present -- nothing was selected, so nothing was eval'd" >&2; \
		failed=1; \
	fi; \
	test "$$failed" -eq 0

eval-live:
	@$(MAKE) --no-print-directory eval EVAL_ARGS=

# ── Changed-files selection: run only the evals whose declared coverage a change touches ─────────
# `evals/ledger.json` maps each eval to `covers` globs; `borg_core.evals.cli select` prints the evals
# a change touches. A change to the ledger, `evals/*`, `borg_core/evals/` or this Makefile selects
# ALL (see borg_core/evals/core.py), and a change touching nothing covered selects NONE.
#
# A SELECTION OF ZERO IS "nothing to run", EXIT 0, AND IT NEVER REACHES THE `eval` RECIPE. The
# selection floor above (found at 0 is a failure) guards a GLOB that matched no harness -- a broken
# tree. Zero SELECTED is a correct answer to "what did this change affect", and routing it through
# that floor would make every docs-only PR red. The two are told apart by who decided: the glob
# floor catches a tree that cannot run anything, the selector's zero is a decision with a reason on
# stderr. Once anything IS selected it runs through `eval` itself via EVAL_ONLY, so EVAL_ARGS
# validation, the per-harness execution floors and the aggregate-don't-abort loop all apply
# unchanged, and a selected harness that is missing is a failure rather than a skip.
#
# Range: EVAL_BASE (default: merge-base with origin/main) .. EVAL_HEAD (default HEAD). For uncommitted
# work or a custom set, EVAL_FILES="a b" replaces the git range. `make eval` remains the full run.
EVAL_HEAD ?= HEAD
EVAL_SELECT = $(if $(EVAL_FILES),--files $(EVAL_FILES),$(if $(EVAL_BASE),--base $(EVAL_BASE)) --head $(EVAL_HEAD))

eval-changed:
	@selected=$$(python3 -m borg_core.evals.cli select $(EVAL_SELECT)) || exit 1; \
	if [ -z "$$selected" ]; then \
		echo "eval-changed: nothing to run -- no changed file is covered by an eval"; \
		exit 0; \
	fi; \
	echo "eval-changed: running" $$selected; \
	$(MAKE) --no-print-directory eval EVAL_ONLY="$$selected"

# The live variant clears EVAL_ARGS exactly as `eval-live` does; it is a developer command and is
# deliberately NOT referenced by any CI workflow.
eval-live-changed:
	@$(MAKE) --no-print-directory eval-changed EVAL_ARGS=
