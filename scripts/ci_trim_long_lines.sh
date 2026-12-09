#!/bin/bash
# Pipes a command's output into the GitHub Actions log with every line cut to 2,000 characters.
#
#   set -o pipefail
#   xcodebuild ... 2>&1 | scripts/ci_trim_long_lines.sh
#
# Flair's Metal link prints a single `metal` command line about 88,000 characters long, and the
# runner drops everything a step prints after a line that long: the rest of the build, the whole
# of `xcodebuild test`, and the TEST FAILED / SUCCEEDED verdict (GOTCHAS #184). Lines are passed
# through as they arrive (no buffering), so a stalled test still shows where it stalled.
exec perl -ne 'BEGIN { $| = 1 } if (length($_) > 2001) { print substr($_, 0, 2000), " … [", length($_) - 1, " characters, cut for the CI log]\n" } else { print }'
