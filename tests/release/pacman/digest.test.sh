#!/usr/bin/env bash
#
# Tests for scripts/release/pacman/digest.sh: the usage, each refusal with its message, and the digest of an
# accepted set. The expected digest is computed here with sha256sum over the same lines, not by calling the script.
set -u

HERE="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT="$HERE/scripts/release/pacman/digest.sh"
NAMES="$HERE/scripts/release/pacman/names.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"; fi
}

run() { out="$(bash "$SCRIPT" "$@" 2>&1)"; rc=$?; }
says() { printf '%s\n' "$out" | grep -c -F -- "$1"; }

# set_of <version> <dir>: one regular file per package of the release, each with its own bytes
set_of() {
	mkdir -p "$2"
	local f
	while IFS= read -r f; do
		printf 'bytes of %s\n' "$f" > "$2/$f"
	done < <(bash "$NAMES" release "$1")
}

# expected <version> <dir>: the digest of the "sha256  name" lines, in the order names.sh gives
expected() {
	local f lines=""
	while IFS= read -r f; do
		lines+="$(sha256sum -- "$2/$f" | awk '{print $1}')  $f"$'\n'
	done < <(bash "$NAMES" release "$1")
	printf '%s' "$lines" | sha256sum | awk '{print $1}'
}

PODMAN_PKG="$(bash "$NAMES" release 6.2.0 | sed -n 1p)"
DOCKER_PKG="$(bash "$NAMES" release 6.2.0 | sed -n 2p)"

echo "the usage:"
for args in "" "6.2.0" "6.2.0 $WORK/set extra"; do
	# shellcheck disable=SC2086 # the words are the arguments
	run $args
	check "'$args' is a usage error, and says how to call it" "2 1" "$rc $(says 'usage: digest.sh <version> <set-dir>')"
done

echo "the folder:"
run 6.2.0 "$WORK/missing"
check "a folder that does not exist is refused, and named" "1 1" "$rc $(says "$WORK/missing is not a directory")"

mkdir -p "$WORK/real"
ln -s "$WORK/real" "$WORK/linked"
run 6.2.0 "$WORK/linked"
check "a symbolic link to a folder is refused, as not a directory" "1 1" "$rc $(says "$WORK/linked is not a directory")"

echo "the version:"
run 6.2 "$WORK/real"
check "a version the packages cannot be named for is refused, and the message names it" "1 1" \
	"$rc $(says 'the packages of 6.2 cannot be named')"

echo "the set of packages:"
set_of 6.2.0 "$WORK/exact"
touch "$WORK/exact/extra-package.pkg.tar.zst"
run 6.2.0 "$WORK/exact"
check "a folder with an extra file is refused, with the message about the set" "1 1 1" \
	"$rc $(says 'the set is not exactly the packages of the release.') $(says 'the set of 6.2.0 is not the expected one')"
check "and the extra file is listed as found" "1" "$(says 'extra-package.pkg.tar.zst')"

set_of 6.2.0 "$WORK/short"
rm "$WORK/short/$DOCKER_PKG"
run 6.2.0 "$WORK/short"
check "a folder missing one package is refused, with the message about the set" "1 1" \
	"$rc $(says 'the set is not exactly the packages of the release.')"

run 6.2.0 "$WORK/empty-but-made"
check "a folder that does not exist under a valid version is refused, not read as empty" "1 1" \
	"$rc $(says "$WORK/empty-but-made is not a directory")"

mkdir -p "$WORK/empty"
run 6.2.0 "$WORK/empty"
check "an empty folder is refused, with the message about the set" "1 1" \
	"$rc $(says 'the set is not exactly the packages of the release.')"

echo "the entries of the set:"
set_of 6.2.0 "$WORK/linkentry"
rm "$WORK/linkentry/$DOCKER_PKG"
ln -s "$WORK/linked" "$WORK/linkentry/$DOCKER_PKG"
run 6.2.0 "$WORK/linkentry"
check "a package that is a symbolic link is refused, and named" "1 1" \
	"$rc $(says "$DOCKER_PKG is not a regular file")"

set_of 6.2.0 "$WORK/direntry"
rm "$WORK/direntry/$PODMAN_PKG"
mkdir "$WORK/direntry/$PODMAN_PKG"
run 6.2.0 "$WORK/direntry"
check "a package that is a folder is refused, and named" "1 1" \
	"$rc $(says "$PODMAN_PKG is not a regular file")"

echo "the digest:"
set_of 6.2.0 "$WORK/good"
run 6.2.0 "$WORK/good"
before="$out"
check "an accepted set prints its digest and exits 0" "0 yes" \
	"$rc $(printf '%s\n' "$out" | grep -qx "$(expected 6.2.0 "$WORK/good")" && echo yes || echo no)"
check "the digest is 64 lowercase hex digits and nothing else" "1" \
	"$(printf '%s\n' "$out" | grep -cxE '[0-9a-f]{64}')"

set_of 6.2.0+r1 "$WORK/rev"
run 6.2.0+r1 "$WORK/rev"
check "a version with a revision is accepted, with its own names" "0 yes" \
	"$rc $(printf '%s\n' "$out" | grep -qx "$(expected 6.2.0+r1 "$WORK/rev")" && echo yes || echo no)"

printf "changed\n" > "$WORK/good/$PODMAN_PKG"
run 6.2.0 "$WORK/good"
check "changing a byte of one package changes the digest" "0 yes" \
	"$rc $([ "$out" = "$before" ] && echo no || echo yes)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
