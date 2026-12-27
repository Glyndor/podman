#!/usr/bin/env bash
#
# Say whether a pull request has to build a native package. It reads the paths the pull request
# changes, one per line, on stdin and prints "true" or "false". The first argument chooses the
# package: "rpm" (the default) or "pacman". Any other argument prints "true".
#
# rpm: "true" when a path is something the rpm packages are built from or checked with: everything
# under scripts/package/ except the Arch-only paths (scripts/package/pacman/, scripts/package/images/arch/
# and scripts/package/verify/pacman-test.sh), the scripts they call (the upstream scripts, the configuration
# installer of scripts/build and the checks of scripts/verify/package-state.sh), the scripts
# that stage and gather them (scripts/release/rpm/ and the check of an upload they share with the
# release, scripts/release/check-upload.sh), the keys that verify upstream tags, the
# three workflows that run the build, the release workflow, and this script. The .deb has its
# own check, build-check.yml, and the scripts of scripts/build change it, not these packages,
# except the one that installs the containers-common configuration.
#
# pacman: "true" when a path is something the Arch packages are built from or checked with: the
# pacman build and its container image, the payload they share with rpm, the test of the
# packages, the upstream pins and keys, the scripts that stage and gather them, the workflows that
# run them, the release workflow, and this script.
#
# It fails open: an empty or unreadable list, or a path git printed quoted, prints "true".
# The workflow reads this file from the base commit, so a pull request cannot rewrite it to
# skip its own build.
#
# Usage: git diff --name-only <base> <head> | decide-package.sh [rpm|pacman]

set -u

mode="${1:-rpm}"
case "$mode" in
	rpm | pacman) ;;
	*) echo true; exit 0 ;;
esac

rpm_path() {
	case "$1" in
		scripts/package/pacman/* | scripts/package/images/arch/* | scripts/package/verify/pacman-test.sh)
			return 1 ;;
		scripts/package/* | scripts/upstream/* | scripts/verify/package-state.sh \
			| scripts/build/install-common-config.sh | keyring/podman/* \
			| scripts/release/rpm/* | scripts/release/check-upload.sh \
			| .github/workflows/reusable-package.yml \
			| .github/workflows/reusable-rpm.yml \
			| .github/workflows/package-check.yml \
			| .github/workflows/release.yml \
			| scripts/ci/decide-package.sh)
			return 0 ;;
	esac
	return 1 # not an rpm path: the file does not feed the rpm build
}

pacman_path() {
	case "$1" in
		scripts/package/pacman/* | scripts/package/images/arch/* \
			| scripts/package/build-payload.sh | scripts/package/verify/pacman-test.sh \
			| scripts/upstream/* | keyring/podman/* \
			| scripts/release/pacman/* | scripts/release/check-upload.sh \
			| .github/workflows/reusable-pacman.yml \
			| .github/workflows/package-check.yml \
			| .github/workflows/release.yml \
			| scripts/ci/decide-package.sh)
			return 0 ;;
	esac
	return 1 # not a pacman path: the file does not feed the pacman build
}

list="$(cat 2>/dev/null)" || { echo true; exit 0; }

seen=0
while IFS= read -r path; do
	[ -n "$path" ] || continue
	seen=1
	path="${path#./}"
	if [ "$mode" = rpm ] && rpm_path "$path"; then echo true; exit 0; fi
	if [ "$mode" = pacman ] && pacman_path "$path"; then echo true; exit 0; fi
	case "$path" in
		\"*) echo true; exit 0 ;;
	esac
done <<< "$list"

[ "$seen" -eq 1 ] || { echo true; exit 0; }
echo false
