#!/usr/bin/env bash
#
# Tests for scripts/release/recipe-package.sh: the id of how the packages are made. It changes when a file that makes
# a package changes, is added or is renamed; it does not change for a file under verify/; it does not depend on the
# locale nor on the directory it is called from; and a tree without scripts/package is refused with status 2. Every
# case runs over a copy of the script in a temporary tree, never over the repository.
set -u

HERE="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"; fi
}

T="$WORK/tree"
fresh() {
	rm -rf "$T"
	mkdir -p "$T/scripts/release" "$T/scripts/package/rpm" "$T/scripts/package/pacman" \
		"$T/scripts/package/images" "$T/scripts/package/verify"
	cp "$HERE/scripts/release/recipe-package.sh" "$T/scripts/release/"
	printf 'Name: podman\n' > "$T/scripts/package/rpm/podman.spec"
	printf 'pkgname=podman\n' > "$T/scripts/package/pacman/PKGBUILD"
	printf 'FROM fedora\n' > "$T/scripts/package/images/Containerfile"
	printf 'fedora\n' > "$T/scripts/package/distros.txt"
	printf 'set -e\n' > "$T/scripts/package/verify/check.sh"
}
# id <dir the script is called from>: the id printed, the status in rc
id() { out="$(cd "$1" && bash "$T/scripts/release/recipe-package.sh" 2>&1)"; rc=$?; }
differs() { if [ "$1" != "$2" ]; then echo 1; else echo 0; fi; }

fresh; id "$WORK"; base="$out"
check "the exit status is 0" "0" "$rc"
check "the id is twelve lowercase hex digits" "1" "$(printf '%s' "$base" | grep -cE '^[0-9a-f]{12}$')"
id "$WORK"
check "the same tree gives the same id twice" "$base" "$out"

fresh; printf 'Version: 6.2\n' >> "$T/scripts/package/rpm/podman.spec"; id "$WORK"
check "a change of an rpm file changes the id" "1" "$(differs "$out" "$base")"
fresh; printf 'pkgver=6.2\n' >> "$T/scripts/package/pacman/PKGBUILD"; id "$WORK"
check "a change of a pacman file changes the id" "1" "$(differs "$out" "$base")"
fresh; printf 'RUN dnf -y update\n' >> "$T/scripts/package/images/Containerfile"; id "$WORK"
check "a change of an image file changes the id" "1" "$(differs "$out" "$base")"
fresh; printf 'debian\n' >> "$T/scripts/package/distros.txt"; id "$WORK"
check "a change of a list changes the id" "1" "$(differs "$out" "$base")"
fresh; printf 'Name: x\n' > "$T/scripts/package/rpm/extra.spec"; id "$WORK"
check "a file added changes the id" "1" "$(differs "$out" "$base")"
fresh; mv "$T/scripts/package/rpm/podman.spec" "$T/scripts/package/rpm/podman-renamed.spec"; id "$WORK"
check "a file renamed changes the id" "1" "$(differs "$out" "$base")"

fresh; printf 'set -e\necho new\n' > "$T/scripts/package/verify/check.sh"; id "$WORK"
check "a change under verify/ does not change the id" "$base" "$out"
fresh; printf 'extra\n' > "$T/scripts/package/verify/extra.sh"; id "$WORK"
check "a file added under verify/ does not change the id" "$base" "$out"
fresh; rm "$T/scripts/package/verify/check.sh"; id "$WORK"
check "a file removed from verify/ does not change the id" "$base" "$out"

# The same tree read under a locale that sorts differently, and from another directory, gives the same id.
fresh; printf 'Name: a\n' > "$T/scripts/package/rpm/Zeta.spec"; printf 'Name: b\n' > "$T/scripts/package/rpm/beta.spec"
printf 'Name: c\n' > "$T/scripts/package/rpm/été.spec"
id "$WORK"; plain="$out"
for loc in C C.utf8 en_GB.UTF-8 en_GB.utf8; do
	if ! locale -a 2>/dev/null | grep -qixF "$loc"; then continue; fi
	out="$(cd "$WORK" && LC_ALL="$loc" bash "$T/scripts/release/recipe-package.sh" 2>&1)"; rc=$?
	check "the id does not depend on the locale ($loc)" "$plain" "$out"
done
id /; check "the id does not depend on the directory it is called from (/)" "$plain" "$out"
id "$T"; check "the id does not depend on the directory it is called from (the tree)" "$plain" "$out"

# A tree without scripts/package is refused with status 2 and its message.
fresh; rm -rf "$T/scripts/package"; id "$WORK"
check "a missing scripts/package exits 2" "2" "$rc"
check "...and says which directory is missing" "1" "$(printf '%s' "$out" | grep -c 'no such directory: .*/scripts/package$')"

echo
echo "$pass passed, $fail failed"
printf 'DONE %s %d %d\n' "${BASH_SOURCE[0]##*/}" "$pass" "$fail"
[ "$fail" -eq 0 ]
