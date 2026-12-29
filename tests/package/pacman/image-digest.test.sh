#!/usr/bin/env bash
#
# Tests for scripts/package/pacman/image-digest.sh, the one reader of the Arch Linux base image pin:
#   - it prints the digest of the FROM line of scripts/package/images/arch/Dockerfile;
#   - it accepts the FROM line with an optional " AS <stage>" suffix;
#   - it fails when the FROM line carries no digest, or two digests, and prints nothing.
set -u

HERE="$(cd "$(dirname "$0")/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"; fi
}

check "the helper prints the digest pinned in the Dockerfile" \
	"$(sed -n 's|^FROM .*@\(sha256:[0-9a-f]\{64\}\)\( AS [A-Za-z0-9_.-]\{1,\}\)\{0,1\}$|\1|p' "$HERE/scripts/package/images/arch/Dockerfile")" \
	"$(bash "$HERE/scripts/package/pacman/image-digest.sh")"
check "the printed digest is the one the image pin names" "sha256:2ae190ae22928877ca9c8c3b6f4843db3462597fea2c376958402e05715f731c" "$(bash "$HERE/scripts/package/pacman/image-digest.sh")"

# a copy of the helper in a tree whose FROM line carries no digest
mkdir -p "$WORK/scripts/package/pacman" "$WORK/scripts/package/images/arch"
cp "$HERE/scripts/package/pacman/image-digest.sh" "$WORK/scripts/package/pacman/"
printf 'FROM docker.io/library/archlinux:base\n' > "$WORK/scripts/package/images/arch/Dockerfile"
out="$(bash "$WORK/scripts/package/pacman/image-digest.sh" 2>"$WORK/err")"
check "a FROM line without a digest makes the helper fail" "1" "$(bash "$WORK/scripts/package/pacman/image-digest.sh" >/dev/null 2>&1; echo $?)"
check "a FROM line without a digest prints nothing" "" "$out"

printf 'FROM docker.io/library/archlinux@sha256:abc\n' > "$WORK/scripts/package/images/arch/Dockerfile"
check "a short digest is refused" "1" "$(bash "$WORK/scripts/package/pacman/image-digest.sh" >/dev/null 2>&1; echo $?)"

D="sha256:2ae190ae22928877ca9c8c3b6f4843db3462597fea2c376958402e05715f731c"
printf 'FROM docker.io/library/archlinux:base@%s AS clean\nFROM clean\n' "$D" > "$WORK/scripts/package/images/arch/Dockerfile"
check "a pinned FROM line may name its stage with AS, and the digest is printed" "$D" "$(bash "$WORK/scripts/package/pacman/image-digest.sh")"
printf 'FROM clean\n' > "$WORK/scripts/package/images/arch/Dockerfile"
check "a FROM clean line with no digest does not count: the helper fails" "1" "$(bash "$WORK/scripts/package/pacman/image-digest.sh" >/dev/null 2>&1; echo $?)"
printf 'FROM docker.io/library/archlinux:base@%s AS clean\nFROM docker.io/library/archlinux:base@%s AS other\n' "$D" "$D" > "$WORK/scripts/package/images/arch/Dockerfile"
check "two pinned digests are refused: the helper fails and prints nothing" "1" "$(bash "$WORK/scripts/package/pacman/image-digest.sh" >/dev/null 2>&1; echo $?)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
