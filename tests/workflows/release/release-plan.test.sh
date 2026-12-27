#!/usr/bin/env bash
#
# Tests for the plan step of .github/workflows/release.yml, read from the workflow and
# run here under the shell GitHub uses. What it hands the rest of the run is decided
# there and nowhere else: whether the newest release carries the second signature,
# which the signing step then refuses to drop, and the commit of each upstream tag,
# which must be an annotated one. read-released.sh and plan-release.sh
# are the real scripts; latest-stable.sh and recipe-id.sh are fakes that answer
# fixed tags, and git and gh answer from the case instead of the network.
set -u

HERE="$(cd "$(dirname "$0")/../../.." && pwd)"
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
	check "the plan step's run block has no expression in it" 0 "$(grep -c '\${{' "$P/run.sh")"
	WS="$P/ws"
	mkdir -p "$WS/scripts/upstream" "$WS/scripts/build" "$WS/scripts/release" "$P/bin"
	cp "$HERE/scripts/release/plan-step.sh" "$WS/scripts/release/"
	cp "$HERE/scripts/release/recipe-package.sh" "$WS/scripts/release/"
	mkdir -p "$WS/scripts/package/verify"
	printf 'build payload\n' > "$WS/scripts/package/build-payload.sh"
	printf 'rpm test\n' > "$WS/scripts/package/verify/rpm-test.sh"
	pk="$(bash "$WS/scripts/release/recipe-package.sh")"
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
	# git ls-remote: the tags of this repository from $TAGS, and the commit of an
	# upstream tag, which a component named in $LIGHTWEIGHT does not have.
	cat > "$P/bin/git" <<'GIT'
#!/usr/bin/env bash
# The commit the checkout is at, which the plan hands on as the one every later job uses.
if [ "$1 $2" = "rev-parse HEAD" ]; then echo "${FAKE_HEAD:-$GITHUB_SHA}"; exit 0; fi
[ "$1" = ls-remote ] || exit 1
if [ "$2" = --tags ]; then
	[ -z "${TAGS_FAIL:-}" ] || { echo "fatal: unable to access the repository" >&2; exit 128; }
	for t in ${TAGS:-}; do printf '0123abcd\trefs/tags/%s\n' "$t"; done
	exit 0
fi
c="${2##*/}"; c="${c%.git}"
case " ${LIGHTWEIGHT:-} " in *" $c "*) exit 0 ;; esac
printf 'c0ffee-%s\t%s\n' "$c" "$3"
GIT
	# gh: the newest release is $LATEST, its components.txt is $COMPONENTS and its
	# assets are $ASSETS; ASSETS_FAIL makes listing them fail.
	cat > "$P/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in "release view") echo "$1 $2 $3" ;; *) echo "$1 $2" ;; esac >> "$GH_LOG"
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
	"release view") [ -z "${ASSETS_FAIL:-}" ] || exit 1; printf '%b' "${ASSETS:-}" ;;
	*) exit 1 ;;
esac
GH
	chmod +x "$P/bin/git" "$P/bin/gh"
	plan() { # [VAR=value]...: runs the step; sets $rc, $out and $P/out
		rm -rf "$P/rt"; mkdir "$P/rt"; : > "$P/out"; : > "$P/gh.log"
		run_step "$P" "$WS" PATH="$P/bin:$PATH" RUNNER_TEMP="$P/rt" GITHUB_OUTPUT="$P/out" GH_LOG="$P/gh.log" \
			GITHUB_SHA=0123456789abcdef0123456789abcdef01234567 GH_TOKEN=a-token GH_REPO=owner/repo \
			REPO_SRC="$HERE" KEYS="$P/keys" RELEASE_VERIFY_PYTHON="$(command -v python3)" "$@"
	}
	said() { sed -n "s/^$1=//p" "$P/out" | paste -sd' '; }
	old='podman v6.1.0\nnetavark v2.1.0\naardvark-dns v2.1.3\nrecipe r1\n'
	ed='components.txt\npodman_6.1.0_amd64.deb\npodman_6.1.0_amd64.deb.sig\n'
	# A release that carries the files of every family this tree builds.
	fam='components.txt\nx.rpm\ny.pkg.tar.zst\n'
	# The records of these releases are signed, as read-released.sh asks, with keys made for the run.
	# shellcheck source=tests/lib/signed-record.sh
	. "$HERE/tests/lib/signed-record.sh"
	signing_repo "$HERE" "$WS" "$P/keys"
	plan
	check "no release yet: a first release, and the newest carries no second signature" \
		"0 true v6.2.0 false" "$rc $(said build) $(said tag) $(said previous_mldsa)"
	plan LATEST=v6.1.0 TAGS=v6.1.0 COMPONENTS="$old" ASSETS="$ed"
	check "the newest release signed with Ed25519 alone: previous_mldsa=false" "0 false" "$rc $(said previous_mldsa)"
	plan LATEST=v6.1.0 TAGS=v6.1.0 COMPONENTS="$old" ASSETS="${ed}podman_6.1.0_amd64.deb.mldsa65.sig\n"
	check "the newest release signed twice: previous_mldsa=true" "0 true" "$rc $(said previous_mldsa)"
	check "and the release is listed and its components fetched once, then its assets asked of that tag" \
		"release list|release download|release download|release view v6.1.0" "$(paste -sd'|' "$P/gh.log")"
	check "and the rest of the plan is unchanged" "true v6.2.0 v6.2.0 c0ffee-podman" "$(said build) $(said tag) $(said podman) $(said podman_sha)"
	plan LATEST=v6.1.0 TAGS=v6.1.0 COMPONENTS="$old" ASSETS_FAIL=1
	check "an asset list that cannot be read stops the plan, and says nothing about the signature" "1 " \
		"$rc $(said previous_mldsa)"
	check "and it says which list" 1 "$(says 'cannot list the assets of release v6.1.0')"
	# Most runs build nothing. There the plan is what it was before the asset list
	# existed: the same calls and the same outputs, so a list that cannot be read
	# cannot turn a run red that had nothing to publish.
	same="podman v6.2.0\nnetavark v2.1.0\naardvark-dns v2.1.3\nrecipe r1\nrecipe-package $pk\n"
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same" ASSETS_FAIL=1
	check "an asset list that cannot be read stops every run, even one with nothing to build" "1 " "$rc $(said build)"
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same" ASSETS="$fam"
	check "nothing to build: the plan succeeds when the newest release carries both families" "0 false" "$rc $(said build)"
	check "and it reads the assets of the newest release" "release list|release download|release download|release view v6.2.0" "$(paste -sd'|' "$P/gh.log")"
	check "and hands on what it always did, and nothing about the signature" \
		"sha build dry_run version podman netavark aardvark recipe podman_sha netavark_sha aardvark_sha" "$(sed 's/=.*//' "$P/out" | paste -sd' ')"
	# A rehearsal builds whether or not something is new, under a version no release can have.
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same" ASSETS="$fam" DRY_RUN=true
	check "a rehearsal with nothing new builds, under the revision no release has, and says it is one" \
		"0 true v6.2.0+r999 true 6.2.0+r999" "$rc $(said build) $(said tag) $(said dry_run) $(said version)"
	plan LATEST=v6.1.0 TAGS=v6.1.0 COMPONENTS="$old" ASSETS="$ed" DRY_RUN=true
	check "a rehearsal when a release is due keeps the tag that release would have" "0 true v6.2.0 true" "$rc $(said build) $(said tag) $(said dry_run)"
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same" ASSETS="$fam" DRY_RUN=false
	check "no rehearsal, nothing new: nothing is built, and it says it is not a rehearsal" "0 false false" "$rc $(said build) $(said dry_run)"
	plan LATEST=v6.2.0 TAGS=v6.2.0 COMPONENTS="$same" ASSETS="$fam"
	check "a run with no dry_run set says false" "false" "$(said dry_run)"
	# The list of tags is read through a pipeline, and a query that fails must not read as a repository with
	# no tags: that would let the plan pick a name that is taken. The shell is the one the workflow gives the
	# step, which stops a failing pipeline only because the workflow says `shell: bash`.
	plan TAGS_FAIL=1
	check "a list of tags that cannot be read stops the plan, and nothing is handed on" "stopped " "$([ "$rc" -ne 0 ] && echo stopped) $(said build)"
	check "and the shell of the step is the one with pipefail" "--noprofile --norc -eo pipefail" "$(cat "$P/shell.flags")"
	# One commit for the whole run: the one the checkout is at, which has to be the one the event
	# named, so that no later job resolves a branch or a tag again.
	plan
	check "the plan hands on the commit it checked out" "0 0123456789abcdef0123456789abcdef01234567" "$rc $(said sha)"
	plan FAKE_HEAD=feedface
	check "a checkout that is not at the commit of the event stops the plan" "1 1" "$rc $(says 'is not a full commit id')"
	plan FAKE_HEAD=89abcdef0123456789abcdef0123456789abcdef
	check "and so does one at a different full commit" "1 1" "$rc $(says 'not at 0123456789abcdef0123456789abcdef01234567')"
	# Each tag must be annotated: the commit the build checks out is the one its peeled
	# ref names, and a lightweight tag has none.
	plan LIGHTWEIGHT=aardvark-dns
	check "an upstream tag that is not annotated stops the plan, and says which" "1 1" \
		"$rc $(says 'aardvark-dns v2.1.3 is not an annotated tag upstream')"
	check "and no commit is handed on for it" "c0ffee-podman c0ffee-netavark " "$(said podman_sha) $(said netavark_sha) $(said aardvark_sha)"
else
	fail=$((fail + 1)); echo "FAIL  release.yml: cannot find the plan step"
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
