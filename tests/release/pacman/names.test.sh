#!/usr/bin/env bash
#
# Tests for scripts/release/pacman/names.sh: the exact names of the two Arch packages of a release, derived from the
# version alone. The names are written out here, so a name that changes shows up, and every argument that cannot give
# them is refused with the usage or the message of the rpm sibling.
set -u

HERE="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT="$HERE/scripts/release/pacman/names.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"; fi
}
run() { out="$(bash "$SCRIPT" "$@" 2>&1)"; rc=$?; }
says() { printf '%s\n' "$out" | grep -c -F -- "$1"; }

run release 6.2.0+r3
check "the release of a revision names the podman package and the docker package, one per line" \
	"0 podman-6.2.0+r3-1-x86_64.pkg.tar.zst|podman-docker-6.2.0+r3-1-any.pkg.tar.zst" "$rc $(paste -sd'|' <<< "$out")"
run release 6.2.0
check "a release without a revision takes the first one" \
	"0 podman-6.2.0+r1-1-x86_64.pkg.tar.zst|podman-docker-6.2.0+r1-1-any.pkg.tar.zst" "$rc $(paste -sd'|' <<< "$out")"
run release 6.2.1+r12
check "a revision of two digits is kept as it is" \
	"0 podman-6.2.1+r12-1-x86_64.pkg.tar.zst|podman-docker-6.2.1+r12-1-any.pkg.tar.zst" "$rc $(paste -sd'|' <<< "$out")"

# --- versions that cannot name a release -------------------------------------------------
for bad in '' v6.2.1 6.2 '6.2.1+r0' '6.2.1; x' '6.2.1+r'; do
	run release "$bad"
	check "'$bad' is not a release version: refused with the message of the rpm sibling" \
		"1 1" "$rc $(says "'$bad' is not a release version")"
done

# --- usage -----------------------------------------------------------------------------------
for args in "" "release" "release 6.2.1 x" "other 6.2.1"; do
	# shellcheck disable=SC2086 # the words are the arguments
	run $args
	check "'$args' is a usage error" 2 "$rc"
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
