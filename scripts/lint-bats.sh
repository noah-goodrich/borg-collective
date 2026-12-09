#!/bin/sh
# Flag a bare, single-line `[[ ... ]]` that is NOT the last command of its @test body, in the given bats files
# (default: tests/*.bats). Under bash 3.2 (macOS /bin/bash) a failing `[[ ]]` that is not the test's last command
# does not trip errexit, so the assertion can be false and the test still passes (#576). CI's bash 5 enforces it.
# Fix a hit with `[ ... ]`, `grep -q`, or `[[ ... ]] || false`. There is no allowlist.
# Exit 0 when clean, 1 with one `file:line:` row per hit on stderr.
[ "$#" -gt 0 ] || set -- tests/*.bats

awk '
FNR == 1 { pend = ""; intest = 0 }
/^@test / { pend = ""; intest = 1; next }
/^}/ { pend = ""; intest = 0; next }
!intest { next }
/^[ \t]*$/ || /^[ \t]*#/ { next }
/^[ \t]*(fi|done|esac|\}|\)|;;)[ \t]*$/ { next }
{
    # a real command line: a pending [[ before it was not the last command of the test
    if (pend != "") { print pend > "/dev/stderr"; bad++; pend = "" }
    line = $0
    if (line ~ /^[ \t]+\[\[ .* \]\][ \t]*$/ && line !~ /\|\|/ && line !~ /&&/) {
        sub(/^[ \t]+/, "", line)
        pend = FILENAME ":" FNR ": bare [[ ]] is not the last command of its test: " line
    }
}
END {
    if (bad > 0) {
        print "lint-bats: " bad " hit(s). Use [ ], grep -q, or [[ ... ]] || false: a failing non-final [[ ]] passes silently on bash 3.2 (#576)" > "/dev/stderr"
        exit 1
    }
}
' "$@"
