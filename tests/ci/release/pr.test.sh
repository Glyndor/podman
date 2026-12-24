#!/usr/bin/env bash
#
# The weekly release pass opens the release pull request from develop into main, enables
# auto-merge on it, and says what waits for a person in one issue. The merge itself is GitHub's.
# A stand-in for gh answers from files and records the writes, with the token that made them.
#
# Requires: bash, jq.
set -euo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp "$HERE/scripts/ci/release/pr.sh" "$WORK/pr.sh"
SCRIPT="$WORK/pr.sh"
pass=0
fail=0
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

mkdir -p "$WORK/bin"
cat >"$WORK/bin/gh" <<'GH'
#!/usr/bin/env bash
# The stand-in: it answers from the files of $CASE and records what it was asked, with the
# token that asked it.
filter=.
url=""
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
	case "${args[i]}" in
	--jq) filter="${args[i + 1]}" ;;
	repos/*) url="${args[i]}" ;;
	esac
done
echo "$* | ${GH_TOKEN:-none}" >>"$CASE/done"
case "$1 $2" in
"pr list") jq -r "$filter" "$CASE/list.json" ;;
"pr view") jq -r "$filter" "$CASE/pr.json" ;;
"pr merge")
	[ ! -e "$CASE/refuse" ] || exit 1
	;;
"issue create") echo "https://github.com/o/r/issues/9" ;;
"issue comment" | "issue reopen" | "issue close") ;;
"api -X")
	case "$3" in
	POST) echo 42 ;;
	esac
	;;
"api "*)
	case "$url" in
	*/issues/*/comments*) jq -r "$filter" "$CASE/comments.json" 2>/dev/null || true ;;
	*/issues?*) jq -r "$filter" "$CASE/issues.json" 2>/dev/null || true ;;
	*/compare/*) jq -r "$filter" "$CASE/compare.json" ;;
	esac
	;;
*) exit 1 ;;
esac
GH
chmod +x "$WORK/bin/gh"

# The days between a date and now, as the script counts them.
days() { # <created at>
	echo $(( ($(date -u +%s) - $(date -u -d "$1" +%s)) / 86400 ))
}

# A case with nothing answered yet.
setup() { # <case>
	mkdir -p "$WORK/$1"
	echo '{"ahead_by": 3}' >"$WORK/$1/compare.json"
	echo '[]' >"$WORK/$1/list.json"
	echo '[]' >"$WORK/$1/issues.json"
	echo '[]' >"$WORK/$1/comments.json"
	: >"$WORK/$1/done"
	jq -n '{createdAt: "2026-01-01T00:00:00Z", autoMergeRequest: null, statusCheckRollup: []}' >"$WORK/$1/pr.json"
}

# The open release pull request of a case: the number, whether auto-merge is on it and the
# checks it reports.
pull() { # <case> [number] [auto] [rollup]
	mkdir -p "$WORK/$1"
	printf '[{"number": %s}]\n' "${2:-42}" >"$WORK/$1/list.json"
	local auto="null"
	[ "${3:-no}" = yes ] && auto='{"enabledAt": "2026-12-02T00:00:00Z", "mergeMethod": "MERGE"}'
	jq -n --argjson a "$auto" --argjson r "${4:-[]}" \
		'{createdAt: "2026-01-01T00:00:00Z", autoMergeRequest: $a, statusCheckRollup: $r}' >"$WORK/$1/pr.json"
}

go() { # <case>
	PATH="$WORK/bin:$PATH" CASE="$WORK/$1" REPO=o/r GH_TOKEN=app-token ISSUE_TOKEN=job-token \
		GITHUB_STEP_SUMMARY="$WORK/$1/summary" GH_TIMEOUT=60 bash "$SCRIPT" >"$WORK/$1/out" 2>&1
}
count() { grep -c -- "$2" "$WORK/$1/done" || true; }
said() { grep -c -- "$2" "$WORK/$1/summary" || true; }

# --- develop is not ahead of main ------------------------------------------------
setup plain
echo '{"ahead_by": 0}' >"$WORK/plain/compare.json"
echo '[{"number": 9, "title": "The release pull request is waiting for a person", "user": {"login": "github-actions[bot]"}, "state": "open", "body": "x"}]' >"$WORK/plain/issues.json"
go plain
check "develop is not ahead of main: no pull request is opened" "0" "$(count plain 'POST repos/o/r/pulls')"
check "and no auto-merge is enabled" "0" "$(count plain 'pr merge')"
check "the summary says there is nothing to release" "1" "$(said plain 'develop is not ahead of main')"
check "and the issue of what waits is closed" "1" "$(count plain 'issue close 9')"

# --- there is no release pull request yet -----------------------------------------
setup open
go open
check "the release pull request is opened" "1" "$(count open 'POST repos/o/r/pulls -f title=chore[(]release[)]: develop into main -f head=develop -f base=main')"
check "and auto-merge is enabled on it" "1" "$(count open 'pr merge 42 -R o/r --auto --merge')"
check "with the token of the app" "1" "$(count open 'pr merge 42 -R o/r --auto --merge | app-token')"
check "and nothing waits for a person" "0" "$(count open 'issue create')"

# --- there is one, and auto-merge is not on it -------------------------------------
setup armed
pull armed 42 no
go armed
check "auto-merge is enabled on the release pull request that was open" "1" "$(count armed 'pr merge 42 -R o/r --auto --merge')"

# --- there is one, and auto-merge is already on it ---------------------------------
setup green
pull green 42 yes '[{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"}]'
go green
check "auto-merge that is already on is left alone" "0" "$(count green 'pr merge')"
check "and nothing waits for a person" "0" "$(count green 'issue create')"
check "the summary says so" "1" "$(said green 'waits for nothing')"

# --- a check that did not succeed --------------------------------------------------
setup red
pull red 42 yes '[{"name": "secret scan", "status": "COMPLETED", "conclusion": "FAILURE"},
	{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"},
	{"name": "package builds", "status": "IN_PROGRESS", "conclusion": null}]'
go red
check "the issue of what waits is opened" "1" "$(count red 'issue create -R o/r --title The release pull request is waiting for a person')"
check "it names the check that did not succeed" "1" "$(count red 'secret scan (failure)')"
check "and not the one that is still running" "0" "$(count red 'package builds')"
check "it says how old the pull request is" "1" "$(count red "is $(days 2026-01-01T00:00:00Z) day(s) old")"
check "and it is written with the token of the job" "1" "$(count red 'issue create -R o/r --title The release pull request is waiting for a person.* | job-token')"
check "and the pull request was read with the token of the app" "1" "$(count red 'pr view 42 -R o/r.* | app-token')"

# --- the issue of last week --------------------------------------------------------
setup again
pull again 42 yes '[{"name": "secret scan", "status": "COMPLETED", "conclusion": "FAILURE"}]'
line="- the release pull request #42 is $(days 2026-01-01T00:00:00Z) day(s) old and these checks did not succeed: secret scan (failure)"
echo '[{"number": 9, "title": "The release pull request is waiting for a person", "user": {"login": "github-actions[bot]"}, "state": "open", "body": "x"}]' >"$WORK/again/issues.json"
jq -n --arg b "$line" '[{user: {login: "github-actions[bot]"}, created_at: "a", updated_at: "a", body: $b}]' >"$WORK/again/comments.json"
go again
check "the issue of last week is updated, not duplicated" "0 0" "$(count again 'issue create') $(count again 'issue comment')"

# --- an issue that was closed -------------------------------------------------------
setup shut
pull shut 42 yes '[{"name": "secret scan", "status": "COMPLETED", "conclusion": "FAILURE"}]'
echo '[{"number": 9, "title": "The release pull request is waiting for a person", "user": {"login": "github-actions[bot]"}, "state": "closed", "body": "x"}]' >"$WORK/shut/issues.json"
go shut
check "an issue that was closed is reopened" "1" "$(count shut 'issue reopen 9')"

# --- auto-merge that GitHub refuses -------------------------------------------------
setup refused
pull refused 42 no
touch "$WORK/refused/refuse"
go refused
check "a refusal of GitHub is written in the issue" "1" "$(count refused 'issue create -R o/r --title The release pull request is waiting for a person')"
check "and it says what was refused" "1" "$(count refused 'has no auto-merge')"
check "and the summary says the pull request waits" "1" "$(said refused 'waits for a person')"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
