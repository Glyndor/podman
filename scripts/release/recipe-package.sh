#!/usr/bin/env bash
#
# Print a short id of how the packages are made: every file under scripts/package that
# changes the bytes or the metadata of a package. That is the build of the rpm and the
# pacman packages, the images they run in, and the lists they read.
#
# scripts/package/verify is left out: it only tests the packages, and a change to a test
# must not publish a version. The writer of a release record (signed-set.sh) and the plan
# (plan-step.sh) both use this script, so they cannot disagree on what counts.
#
# Usage: recipe-package.sh    (the repository is the one this script is in)

set -euo pipefail

here="$(cd "$(dirname "$0")/../.." && pwd)"
dir="$here/scripts/package"
[ -d "$dir" ] || { echo "no such directory: $dir" >&2; exit 2; }

(cd "$dir" && find . -path ./verify -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) | sha256sum | cut -c1-12
