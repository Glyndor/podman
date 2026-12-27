#!/usr/bin/env bash
#
# The digest of the Arch packages of a release, as the build job reports it and the signing job checks it: the
# sha256 of the "sha256  name" lines of the packages, in the order names.sh gives. The folder must hold exactly the
# packages of the release, and each is hashed where it is.
#
# Usage: digest.sh <version> <set-dir>
# Exit 0 when the digest is printed, 1 when the folder is not exactly the release, 2 for a usage error.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() { echo "usage: digest.sh <version> <set-dir>" >&2; exit 2; }
die() { echo "$*" >&2; exit 1; }

[ "$#" -eq 2 ] || usage
version="$1" set="$2"
[ -d "$set" ] && [ ! -L "$set" ] || die "$set is not a directory"
release="$(bash "$here/names.sh" release "$version")" || die "the packages of $version cannot be named"
want="$(LC_ALL=C sort <<< "$release")"
got="$(find "$set" -mindepth 1 -maxdepth 1 -printf '%f\n' | LC_ALL=C sort)"
[ "$got" = "$want" ] || { printf 'the set is not exactly the packages of the release.\nexpected:\n%s\nfound:\n%s\n' "$want" "$got" >&2; die "the set of $version is not the expected one"; }
lines=""
while IFS= read -r name; do
	[ "$(stat -c %F -- "$set/$name")" = "regular file" ] || die "$name is not a regular file"
	sum="$(sha256sum -- "$set/$name")"
	lines+="${sum%% *}  $name"$'\n'
done <<< "$release"
sum="$(printf '%s' "$lines" | sha256sum)"
printf '%s\n' "${sum%% *}"
