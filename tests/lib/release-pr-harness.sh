# shellcheck shell=bash
#
# What the suites of tests/ci/release/ share: a stand-in for gh that answers from the files of one case and records each
# call with the token that made it, and the helpers that run the release pass against it. Sourced, never run: a suite sets
# HERE, sources this file and calls harness_init. A case is a folder of $WORK named after it, filled by setup and pull.
# A case with the file refuse-events or refuse-rules in it makes the read of issue events or of the rules of a branch fail.

harness_init() {
	WORK="$(mktemp -d)"
	trap 'rm -rf "$WORK"' EXIT
	cp "$HERE/scripts/ci/release/pr.sh" "$WORK/pr.sh"
	SCRIPT="$WORK/pr.sh"
	pass=0
	fail=0
	mkdir -p "$WORK/bin"
	cat >"$WORK/bin/gh" <<'GH'
#!/usr/bin/env bash
# The stand-in: it answers from the files of $CASE and records what it was asked, with the token that asked it.
filter=.
url=""
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
	case "${args[i]}" in
	--jq) filter="${args[i + 1]}" ;;
	repos/*) [ -n "$url" ] || url="${args[i]}" ;;
	esac
done
line="$(printf '%s ' "$@" | tr '\n' ' ')"
echo "${line% } | ${GH_TOKEN:-none}" >>"$CASE/done"
printf '%s\n--\n' "$*" >>"$CASE/raw"
case "$1 $2" in
"pr view") jq -r "$filter" "$CASE/pr.json" ;;
"pr merge")
	[ ! -e "$CASE/refuse" ] || exit 1
	# GitHub turns auto-merge on, unless the case says that the answer of the call is lost.
	if [ ! -e "$CASE/silent" ]; then
		jq '.autoMergeRequest = {enabledAt: "2026-12-02T00:00:00Z", mergeMethod: "MERGE"}' "$CASE/pr.json" >"$CASE/pr.new" &&
			mv "$CASE/pr.new" "$CASE/pr.json"
	fi
	;;
"issue create") echo "https://github.com/o/r/issues/9" ;;
"issue comment" | "issue reopen" | "issue close" | "issue edit") ;;
"api -X")
	jq --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '.createdAt = $t' "$CASE/pr.json" >"$CASE/pr.new" && mv "$CASE/pr.new" "$CASE/pr.json"
	echo 42
	;;
"api "*)
	# A case can make one read fail, as GitHub does when it refuses it or does not answer.
	case "$url" in
	*/issues/*/events*) [ ! -e "$CASE/refuse-events" ] || { echo "gh: Resource not accessible by integration (HTTP 403)" >&2; exit 1; } ;;
	*/rules/branches/*) [ ! -e "$CASE/refuse-rules" ] || { echo "gh: Resource not accessible by integration (HTTP 403)" >&2; exit 1; } ;;
	esac
	case "$url" in
	*/issues/*/comments*) jq -r "$filter" "$CASE/comments.json" ;;
	*/issues/*/events*) jq -r "$filter" "$CASE/events.json" ;;
	*/issues?*) jq -r "$filter" "$CASE/issues.json" ;;
	*/pulls?state=open*) jq -r "$filter" "$CASE/pulls_open.json" ;;
	*/pulls?state=closed*) jq -r "$filter" "$CASE/pulls_closed.json" ;;
	*/compare/*) jq -r "$filter" "$CASE/compare.json" ;;
	*/rules/branches/*) jq -r "$filter" "$CASE/rules.json" ;;
	*) exit 1 ;;
	esac
	;;
*) exit 1 ;;
esac
GH
	chmod +x "$WORK/bin/gh"
}

check() { # <description> <expected> <actual>
	if [ "$2" = "$3" ]; then
		pass=$((pass + 1))
		echo "ok    $1"
	else
		fail=$((fail + 1))
		echo "FAIL  $1"
		echo "        expected: $2"
		echo "        actual:   $3"
	fi
}

finish() { # the verdict of the suite: the last line, and the exit status
	echo "$pass passed, $fail failed"
	[ "$fail" -eq 0 ]
}

# The days between a date and now, as the script counts them.
days() { # <created at>
	echo $(( ($(date -u +%s) - $(date -u -d "$1" +%s)) / 86400 ))
}

# A case with develop ahead of main, no release pull request yet, no issue, no comment, no check and no closed pull request.
setup() { # <case>
	local c="$WORK/$1"
	mkdir -p "$c"
	echo '{"ahead_by": 3}' >"$c/compare.json"
	echo '[]' >"$c/pulls_open.json"
	echo '[]' >"$c/pulls_closed.json"
	echo '[]' >"$c/rules.json"
	echo '[]' >"$c/issues.json"
	echo '[]' >"$c/comments.json"
	echo '[]' >"$c/events.json"
	: >"$c/done"
	jq -n '{createdAt: "2026-01-01T00:00:00Z", autoMergeRequest: null, statusCheckRollup: [], headRefName: "develop", baseRefName: "main", isCrossRepository: false}' >"$c/pr.json"
}

# The open release pull request of a case: its number, whether auto-merge is on it and the checks it reports. Its head is
# this repository's develop, which is what the pass looks for.
pull() { # <case> [number] [auto] [rollup]
	local c="$WORK/$1"
	mkdir -p "$c"
	printf '[{"number": %s, "head": {"ref": "develop", "repo": {"full_name": "o/r"}}}]\n' "${2:-42}" >"$c/pulls_open.json"
	local auto="null"
	[ "${3:-no}" = yes ] && auto='{"enabledAt": "2026-12-02T00:00:00Z", "mergeMethod": "MERGE"}'
	jq -n --argjson a "$auto" --argjson r "${4:-[]}" \
		'{createdAt: "2026-01-01T00:00:00Z", autoMergeRequest: $a, statusCheckRollup: $r, headRefName: "develop", baseRefName: "main", isCrossRepository: false}' >"$c/pr.json"
}

# Runs the pass on a case. FORCE_VALUE sets the input `force`, and the exit status is kept in <case>/rc.
go() { # <case>
	local rc=0
	PATH="$WORK/bin:$PATH" CASE="$WORK/$1" REPO=o/r GH_TOKEN=app-token ISSUE_TOKEN=job-token \
		FORCE="${FORCE_VALUE:-false}" GITHUB_STEP_SUMMARY="$WORK/$1/summary" GH_TIMEOUT=60 \
		bash "$SCRIPT" >"$WORK/$1/out" 2>&1 || rc=$?
	echo "$rc" >"$WORK/$1/rc"
}
count() { grep -c -- "$2" "$WORK/$1/done" || true; }
said() { grep -c -- "$2" "$WORK/$1/summary" || true; }
code() { cat "$WORK/$1/rc"; }
