#!/usr/bin/env bash
#
# Tests for scripts/release/plan-step.sh, the plan step of .github/workflows/release.yml, run as
# the workflow runs it (the step is read from the workflow). The refusals are the commit check
# against the event, and the annotated-tag check of each upstream tag; the rest is what the step
# writes to GITHUB_OUTPUT. The script and the planning scripts are real. latest-stable.sh and
# recipe-id.sh are fakes that answer fixed tags, and git and gh answer from the case, so nothing
# reaches the network.
set -u

HERE="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"; fi
}

# shellcheck source=tests/lib/workflow-step.sh
. "$HERE/tests/lib/workflow-step.sh"

P="$WORK/plan"
if step release.yml plan "name=Decide whether a new release is needed" "$P"; then
	WS="$P/ws"
	mkdir -p "$WS/scripts/upstream" "$WS/scripts/build" "$WS/scripts/release" "$P/bin"
	cp "$HERE/scripts/release/plan-step.sh" "$WS/scripts/release/"
	cp "$HERE/scripts/upstream/read-released.sh" "$HERE/scripts/upstream/plan-release.sh" "$HERE/scripts/upstream/repo.sh" "$WS/scripts/upstream/"
	cat > "$WS/scripts/upstream/latest-stable.sh" <<'SH'
#!/bin/sh
case "$1" in
	*/podman.git) echo v6.2.0 ;;
	*/netavark.git) echo v2.1.0 ;;
	*/aardvark-dns.git) echo v2.1.3 ;;
esac
SH
	printf '#!/bin/sh\necho r1\n' > "$WS/scripts/build/recipe-id.sh"
	# The package recipe is the real script, over a package tree of its own: the tests below change
	# a file of it and of its verify/ and see what the plan does.
	cp "$HERE/scripts/release/recipe-package.sh" "$WS/scripts/release/"
	mkdir -p "$WS/scripts/package/verify"
	printf 'build payload\n' > "$WS/scripts/package/build-payload.sh"
	printf 'rpm test\n' > "$WS/scripts/package/verify/rpm-test.sh"
	pk="$(bash "$WS/scripts/release/recipe-package.sh")"
	# git: the checkout is at $FAKE_HEAD (default $GITHUB_SHA); the tags of the repository come from
	# $TAGS; an upstream tag is annotated, and its commit is c0ffee-<component>, unless the component
	# is named in $LIGHTWEIGHT, which has no peeled ref.
	cat > "$P/bin/git" <<'GIT'
#!/usr/bin/env bash
if [ "$1 $2" = "rev-parse HEAD" ]; then echo "${FAKE_HEAD:-$GITHUB_SHA}"; exit 0; fi
[ "$1" = ls-remote ] || exit 1
if [ "$2" = --tags ]; then
	for t in ${TAGS:-}; do printf '0123abcd\trefs/tags/%s\n' "$t"; done
	exit 0
fi
c="${2##*/}"; c="${c%.git}"
case " ${LIGHTWEIGHT:-} " in *" $c "*) exit 0 ;; esac
printf 'c0ffee-%s\t%s\n' "$c" "$3"
GIT
	# gh: the newest release is $LATEST, its components.txt is $COMPONENTS and its assets are $ASSETS.
	cat > "$P/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
	"release list") printf '%s\n' "${LATEST:-}" ;;
	"release download")
		signature=0; case " $* " in *" components.txt.sig "*) signature=1 ;; esac
		while [ $# -gt 0 ]; do
			if [ "$1" = --output ]; then
				record="$2"; [ "$signature" = 0 ] || record="$2.record"
				{ printf 'release %s\n' "$LATEST"; printf '%b' "$COMPONENTS"; } > "$record"
				if [ "$signature" = 1 ]; then
					. "$REPO_SRC/tests/lib/signed-record.sh"
					sign_record "$REPO_SRC" "$KEYS" "$record" && cp "$record.sig" "$2"
				fi
				exit
			fi
			shift
		done
		exit 1 ;;
	"release view") printf '%b' "${ASSETS-${FAMILIES:-}}" ;;
	*) exit 1 ;;
esac
GH
	chmod +x "$P/bin/git" "$P/bin/gh"
	plan() { # [VAR=value]...: runs the step; sets $rc and $out, and $P/out for what it wrote
		rm -rf "$P/rt"; mkdir "$P/rt"; : > "$P/out"
		run_step "$P" "$WS" PATH="$P/bin:$PATH" RUNNER_TEMP="$P/rt" GITHUB_OUTPUT="$P/out" \
			GITHUB_SHA=0123456789abcdef0123456789abcdef01234567 GH_TOKEN=a-token GH_REPO=owner/repo \
			REPO_SRC="$HERE" KEYS="$P/keys" RELEASE_VERIFY_PYTHON="$(command -v python3)" FAMILIES="$fam" "$@"
	}
	said() { sed -n "s/^$1=//p" "$P/out" | paste -sd' '; }
	ed='components.txt\npodman_6.1.0_amd64.deb\npodman_6.1.0_amd64.deb.sig\n'
	old='podman v6.1.0\nnetavark v2.1.0\naardvark-dns v2.1.3\nrecipe r1\n'
	same="podman v6.2.0\nnetavark v2.1.0\naardvark-dns v2.1.3\nrecipe r1\nrecipe-package $pk\n"
	# The files of a release: its components.txt and, for each family this tree builds, a package.
	fam='components.txt\nx.rpm\ny.pkg.tar.zst\n'
	# shellcheck source=tests/lib/signed-record.sh
	. "$HERE/tests/lib/signed-record.sh"
	signing_repo "$HERE" "$WS" "$P/keys"

	# The commit check: the checkout must be a full lowercase commit id, and the one the event named.
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	# shellcheck disable=SC2154 # rc is set by run_step, of tests/lib/workflow-step.sh
	check "a checkout at the event's commit is accepted" 0 "$rc"
	check "and the step hands on that commit as sha" "0123456789abcdef0123456789abcdef01234567" "$(said sha)"
	plan FAKE_HEAD=feedface LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "a checkout that is not a commit id stops the step, and says so" "1 1" \
		"$rc $(says "the checkout is at 'feedface', which is not a full commit id")"
	check "and nothing is handed on before that check" "" "$(said sha)$(said build)"
	plan FAKE_HEAD=feedface GITHUB_SHA=feedface LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "a short event commit that the checkout matches is still refused as not full" "1 1" \
		"$rc $(says "the checkout is at 'feedface', which is not a full commit id")"
	check "and nothing is handed on for it" "" "$(said sha)$(said build)"
	plan FAKE_HEAD=0123456789ABCDEF0123456789ABCDEF01234567 LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "an upper-case commit id is not a full commit id" "1 1" \
		"$rc $(says 'which is not a full commit id')"
	plan FAKE_HEAD=0123456789abcdef0123456789abcdef012345 LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "a commit id one character short is refused as not full" "1 1" \
		"$rc $(says 'which is not a full commit id')"
	plan FAKE_HEAD=89abcdef0123456789abcdef0123456789abcdef LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "a full commit id that is not the event's is refused, and the message names both" "1 1" \
		"$rc $(says 'the checkout is at 89abcdef0123456789abcdef0123456789abcdef, not at 0123456789abcdef0123456789abcdef01234567')"
	check "and nothing is handed on after it" "" "$(said sha)$(said build)"
	plan FAKE_HEAD=0123456789abcdef0123456789abcdef01234567 GITHUB_SHA= LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "an empty event commit refuses every checkout, and says what it is not at" "1 1" "$rc $(says 'not at ')"

	# The annotated-tag check: each upstream tag must have a peeled commit.
	plan LIGHTWEIGHT=aardvark-dns LATEST=v6.1.0 TAGS=v6.1.0 COMPONENTS="$old" ASSETS="$ed"
	check "an upstream tag that is not annotated stops the step, and says which" "1 1" \
		"$rc $(says 'aardvark-dns v2.1.3 is not an annotated tag upstream')"
	check "and the commits written before it are kept, and none for it" "c0ffee-podman c0ffee-netavark " \
		"$(said podman_sha) $(said netavark_sha) $(said aardvark_sha)"
	plan LIGHTWEIGHT=podman LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "the first of the upstream tags being lightweight is refused, and says so" "1 1" \
		"$rc $(says 'podman v6.2.0 is not an annotated tag upstream')"

	# What a build writes: the plan, the signature flag, the version and the components.
	plan LATEST=v6.1.0 TAGS=v6.1.0 COMPONENTS="$old" ASSETS="$ed"
	check "a release due is built, under the tag it names" "0 true v6.2.0" "$rc $(said build) $(said tag)"
	check "the version is the tag without its leading v" "6.2.0" "$(said version)"
	check "and the components and their commits are written" \
		"v6.2.0 c0ffee-podman c0ffee-netavark" "$(said tag) $(said podman_sha) $(said netavark_sha)"
	check "the recipe is written with its id" "r1" "$(said recipe)"
	check "and a build with no second signature says so" "0 false" "$rc $(said previous_mldsa)"
	plan LATEST=v6.1.0 TAGS=v6.1.0 COMPONENTS="$old" ASSETS="${ed}podman_6.1.0_amd64.deb.mldsa65.sig\n"
	check "a build after a release signed twice says so" "0 true" "$rc $(said previous_mldsa)"

	# What a run that builds nothing writes: no signature flag and no list of assets.
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "nothing new: the step builds nothing and writes no signature flag" "0 false" \
		"$rc $(said build)$(said previous_mldsa)"
	check "and it writes no version, since no tag is planned" "" "$(said version)"
	check "dry_run is false when the variable is unset" "false" "$(said dry_run)"

	# A rehearsal builds under the revision no release has, and says it is one.
	plan DRY_RUN=true LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same" ASSETS="$fam"
	check "a rehearsal with nothing new builds under the revision no release has" \
		"0 true v6.2.0+r999 6.2.0+r999 true" "$rc $(said build) $(said tag) $(said version) $(said dry_run)"
	plan DRY_RUN=true LATEST=v6.1.0 TAGS=v6.1.0 COMPONENTS="$old" ASSETS="$ed"
	check "a rehearsal when a release is due keeps the tag that release would have" "0 true v6.2.0 true" \
		"$rc $(said build) $(said tag) $(said dry_run)"
	plan DRY_RUN=false LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "DRY_RUN=false is not a rehearsal" "0 false" "$rc $(said dry_run)"

	# The packages: the record carries the id of how they are made, and the release has the files
	# of each family. A change to a package builds; a change to its verify/ tests does not.
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "the same recipe and package recipe, with both families: nothing" "0 false" "$rc $(said build)"
	cp "$WS/scripts/package/verify/rpm-test.sh" "$P/rpm-test.orig"
	printf 'rpm test, changed\n' > "$WS/scripts/package/verify/rpm-test.sh"
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "only verify/ changed: nothing" "0 false" "$rc $(said build)"
	cp "$P/rpm-test.orig" "$WS/scripts/package/verify/rpm-test.sh"
	cp "$WS/scripts/package/build-payload.sh" "$P/payload.orig"
	printf 'build payload, changed\n' > "$WS/scripts/package/build-payload.sh"
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "a package file changed: the next revision" "0 true v6.2.0+r2" "$rc $(said build) $(said tag)"
	cp "$P/payload.orig" "$WS/scripts/package/build-payload.sh"
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same" ASSETS="components.txt\nx.rpm\n"
	check "the release has no .pkg.tar.zst: the next revision" "0 true v6.2.0+r2" "$rc $(said build) $(said tag)"
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="podman v6.2.0\nnetavark v2.1.0\naardvark-dns v2.1.3\nrecipe r1\n"
	check "a record without a recipe-package line builds once: the next revision" "0 true v6.2.0+r2" \
		"$rc $(said build) $(said tag)"
	# Without the package tree there is no id to write: the step stops, and writes no build.
	mv "$WS/scripts/package" "$P/package.orig"
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same"
	check "a package recipe that cannot be read stops the plan, and nothing is built" "1 " "$rc $(said build)"
	mv "$P/package.orig" "$WS/scripts/package"
else
	fail=$((fail + 1)); echo "FAIL  release.yml: cannot find the plan step"
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
