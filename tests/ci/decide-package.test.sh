#!/usr/bin/env bash
#
# Tests for scripts/ci/decide-package.sh: every path that has to build the native packages
# does, nothing else does, and anything it cannot read builds them.
set -u

HERE="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$HERE/scripts/ci/decide-package.sh"
pass=0; fail=0

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"; fi
}

decide() { printf "$1" | bash "$SCRIPT"; }

for p in \
	scripts/package/build-payload.sh \
	scripts/package/rpm/podman.spec \
	scripts/package/images/fc45/Dockerfile \
	scripts/package/distros.txt \
	scripts/upstream/verify-tag.sh \
	scripts/verify/package-state.sh \
	scripts/build/install-common-config.sh \
	keyring/podman/containers.gpg \
	.github/workflows/reusable-package.yml \
	.github/workflows/package-check.yml \
	.github/workflows/release.yml \
	scripts/ci/decide-package.sh; do
	check "builds for $p" true "$(decide "$p\n")"
done

for p in \
	README.md \
	docs/x.md \
	tests/package/x.test.sh \
	.github/workflows/tests.yml \
	.github/workflows/build-check.yml \
	.github/workflows/reusable-build.yml \
	scripts/build/build-deb.sh \
	scripts/build/Dockerfile \
	scripts/verify/smoke-test.sh \
	scripts/quality/check-secrets.sh \
	scripts/ci/decide-build.sh \
	scripts/packager/a.sh; do
	check "does not build for $p" false "$(decide "$p\n")"
done

for p in scripts/release/rpm/names.sh scripts/release/rpm/collect.sh scripts/release/check-upload.sh .github/workflows/reusable-rpm.yml; do
	check "builds for $p, which stages or gathers the packages" true "$(decide "$p\n")"
done
check "does not build for the rest of the release scripts" false "$(decide 'scripts/release/signed-set.sh\n')"

check "one matching path among others" true "$(decide 'README.md\ndocs/x.md\nscripts/package/distros.txt\n')"
check "matching path first" true "$(decide 'scripts/package/distros.txt\nREADME.md\n')"
check "only paths that do not match" false "$(decide 'README.md\ndocs/x.md\ntests/ci/x.test.sh\n')"
check "no trailing newline" true "$(decide 'README.md\nscripts/package/distros.txt')"
check "leading ./ is ignored" true "$(decide './scripts/package/distros.txt\n')"

check "empty input" true "$(decide '')"
check "only a newline" true "$(decide '\n')"
check "only blank lines" true "$(decide '\n\n\n')"
check "a quoted path" true "$(decide 'README.md\n"docs/caf\\303\\251.md"\n')"
out="$(bash "$SCRIPT" < /dev/null)"; check "stdin closed" true "$out"
out="$(bash "$SCRIPT" < "$HERE/tests/ci" 2>/dev/null)"; check "unreadable stdin" true "$out"

decide_pacman() { printf '%b' "$1" | bash "$SCRIPT" pacman; }

for p in \
	scripts/package/pacman/run-build.sh \
	scripts/package/images/arch/Dockerfile \
	scripts/package/build-payload.sh \
	scripts/package/verify/pacman-test.sh \
	scripts/upstream/verify-tag.sh \
	keyring/podman/containers.gpg \
	scripts/release/pacman/names.sh \
	scripts/release/check-upload.sh \
	.github/workflows/reusable-pacman.yml \
	.github/workflows/package-check.yml \
	.github/workflows/release.yml \
	scripts/ci/decide-package.sh; do
	check "pacman builds for $p" true "$(decide_pacman "$p\n")"
done

for p in \
	scripts/package/rpm/podman.spec \
	scripts/package/images/fc45/Dockerfile \
	scripts/package/distros.txt \
	scripts/release/rpm/names.sh \
	scripts/verify/package-state.sh \
	.github/workflows/reusable-rpm.yml \
	.github/workflows/reusable-build.yml \
	scripts/build/build-deb.sh \
	README.md; do
	check "pacman does not build for $p" false "$(decide_pacman "$p\n")"
done

for p in \
	scripts/package/pacman/run-build.sh \
	scripts/package/images/arch/Dockerfile \
	scripts/package/verify/pacman-test.sh; do
	check "rpm does not build for the Arch-only $p" false "$(decide "$p\n")"
done
check "rpm: Arch-only paths with the shared payload build" true "$(decide 'scripts/package/pacman/run-build.sh\nscripts/package/build-payload.sh\n')"
check "rpm: Arch-only paths with an rpm path build" true "$(decide 'scripts/package/pacman/run-build.sh\nscripts/package/rpm/podman.spec\n')"
check "rpm: the pins build with the Arch paths" true "$(decide 'scripts/package/pacman/run-build.sh\nscripts/upstream/verify-tag.sh\n')"
check "rpm does not build for scripts/release/pacman/names.sh" false "$(decide 'scripts/release/pacman/names.sh\n')"

check "pacman: one matching path among others" true "$(decide_pacman 'README.md\nscripts/package/pacman/run-build.sh\n')"
check "pacman: empty input" true "$(decide_pacman '')"
check "pacman: a quoted path" true "$(decide_pacman '"docs/caf\\303\\251.md"\n')"
check "unknown mode builds" true "$(printf 'README.md\n' | bash "$SCRIPT" deb)"
check "default mode is rpm" true "$(printf 'scripts/package/distros.txt\n' | bash "$SCRIPT")"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
