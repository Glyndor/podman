#!/usr/bin/env bash
#
# The exact names of the Arch packages a release is made of, derived from the version alone, never from anything a
# build job left behind. Every job that stages, gathers, checks, signs or publishes asks this script, so "a package is
# missing" and "a package too many" are the same comparison everywhere.
#
#   release <version>             what the release carries: the podman package of x86_64 and the podman-docker package,
#                                 which is architecture-independent (any), one per line
#
# <version> is the release version, the tag without its leading v (X.Y.Z or X.Y.Z+rN). The names are those that
# scripts/package/pacman/build-pacman.sh writes: <name>-<version>-1-<arch>.pkg.tar.zst, with the version X.Y.Z+rR. The
# "+" stays in the name, as it does in the .deb and the rpm names of the same release.
#
# Usage: names.sh release <version>
# Exit 0 when the names are printed, 1 when the version cannot name a release, 2 for a usage error.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() { echo "usage: names.sh release <version>" >&2; exit 2; }
die() { echo "$*" >&2; exit 1; }

[ "$#" -eq 2 ] && [ "$1" = release ] || usage

vr="$(bash "$here/../../package/package-version.sh" "$2")" || die "'$2' is not a release version"
printf 'podman-%s-1-x86_64.pkg.tar.zst\npodman-docker-%s-1-any.pkg.tar.zst\n' "$vr" "$vr"
