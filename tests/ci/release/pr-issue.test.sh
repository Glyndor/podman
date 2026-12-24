#!/usr/bin/env bash
#
# The issue of what waits for a person, as the release pass writes it: one comment for a new wait and none for the same
# wait a week later, the body that says what waits now with its age, a check still running or never run keeping it open, an
# age that cannot be read, and check names that cannot write lines into it. The stand-in for gh is in
# tests/lib/release-pr-harness.sh.
#
# Requires: bash, jq.
set -euo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=tests/lib/release-pr-harness.sh
. "$HERE/tests/lib/release-pr-harness.sh"
harness_init

BOT_ISSUE='[{"number": 9, "title": "The release pull request is waiting for a person", "user": {"login": "github-actions[bot]"}, "state": "open", "body": "x"}]'
REQUIRED_TEST='[{"type": "required_status_checks", "parameters": {"required_status_checks": [{"context": "test"}]}}]'

# --- the same failure a week later says the same thing: no second comment ----------------
setup weekly
pull weekly 42 yes '[{"name": "secret scan", "status": "COMPLETED", "conclusion": "FAILURE"}]'
echo "$BOT_ISSUE" >"$WORK/weekly/issues.json"
jq -n '[{user: {login: "github-actions[bot]"}, created_at: "a", updated_at: "a", body: "- the release pull request #42 is 7 day(s) old and these checks did not succeed: secret scan (failure)"}]' >"$WORK/weekly/comments.json"
jq '.createdAt = "2026-01-01T00:00:00Z"' "$WORK/weekly/pr.json" >"$WORK/weekly/pr.new" && mv "$WORK/weekly/pr.new" "$WORK/weekly/pr.json"
go weekly
check "the age in the comment changes and no comment is added" "0" "$(count weekly 'issue comment')"
check "and no second issue is opened" "0" "$(count weekly 'issue create')"
check "the body of the issue is rewritten with the age of this week" "1" \
	"$(count weekly "issue edit 9 .*is $(days 2026-01-01T00:00:00Z) day(s) old")"

# --- a check that is still running keeps the issue open -------------------------------
setup running
pull running 42 yes '[{"name": "package builds", "status": "IN_PROGRESS", "conclusion": null}]'
echo "$BOT_ISSUE" >"$WORK/running/issues.json"
go running
check "the issue is not closed while a check runs" "0" "$(count running 'issue close')"
check "its body says which check is not finished" "1" "$(count running 'issue edit 9 .*package builds (not finished)')"

# --- a required check that never ran keeps the issue open ------------------------------
setup neverran
pull neverran 42 yes '[]'
echo "$REQUIRED_TEST" >"$WORK/neverran/rules.json"
echo "$BOT_ISSUE" >"$WORK/neverran/issues.json"
go neverran
check "the issue is not closed when a required check has not run" "0" "$(count neverran 'issue close')"
check "its body says the required check has not run" "1" "$(count neverran 'issue edit 9 .*test (has not run)')"

# --- a required check that passed lets the issue close -----------------------------------
setup passed
pull passed 42 yes '[{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"}]'
echo "$REQUIRED_TEST" >"$WORK/passed/rules.json"
echo "$BOT_ISSUE" >"$WORK/passed/issues.json"
go passed
check "a required check that passed does not hold the issue" "1" "$(count passed 'issue close 9')"

# --- a date that cannot be read is reported as an unknown age -----------------------------
setup undated
pull undated 42 yes '[{"name": "secret scan", "status": "COMPLETED", "conclusion": "FAILURE"}]'
jq '.createdAt = "not a date"' "$WORK/undated/pr.json" >"$WORK/undated/pr.new" && mv "$WORK/undated/pr.new" "$WORK/undated/pr.json"
go undated
check "the age is reported as one that could not be read" "1" "$(count undated 'of an age that could not be read')"
check "and not as zero days old" "0" "$(count undated 'is 0 day(s) old')"

# --- a check name cannot write a line of its own into the issue ---------------------------
setup forged
pull forged 42 yes '[{"name": "secret\nscan", "status": "COMPLETED", "conclusion": "FAILURE"}]'
go forged
check "the check name reaches the issue without the line break" "1" "$(grep -c 'secretscan (failure)' "$WORK/forged/raw" || true)"
check "and no line of the issue starts with the rest of the name" "0" "$(grep -c '^scan (failure)' "$WORK/forged/raw" || true)"

# --- a required context from the ruleset cannot write a line of its own either, nor be longer than 120 --
setup forgedcontext
pull forgedcontext 42 yes '[]'
long="$(printf 'a%.0s' {1..200})"
jq -n --arg long "$long" '[{type: "required_status_checks", parameters: {required_status_checks: [{context: "real check\nforged: a line of its own"}, {context: $long}]}}]' >"$WORK/forgedcontext/rules.json"
echo "$BOT_ISSUE" >"$WORK/forgedcontext/issues.json"
go forgedcontext
check "the required context reaches the issue without the line break" "1" "$(count forgedcontext 'issue edit 9 .*real checkforged: a line of its own (has not run)')"
check "and no line of what was recorded begins with the rest of it" "0" "$(grep -c '^forged:' "$WORK/forgedcontext/raw" || true)"
check "a required context of 200 letters reaches the issue at 120 of them" "1" "$(count forgedcontext 'issue edit 9 .*[^a]a\{120\} (has not run)')"
check "and not at 121" "0" "$(count forgedcontext 'a\{121\}')"

# --- checks of a pull request younger than a day are not yet a wait ---------------------
# age <case> <hours|unreadable>: the pull request of the case was created that many hours ago, or with a date that cannot be read.
age() {
	local c="$WORK/$1"
	if [ "$2" = unreadable ]; then
		jq '.createdAt = "not a date"' "$c/pr.json" >"$c/pr.new"
	else
		jq --arg t "$(date -u -d "@$(( $(date +%s) - $2 * 3600 ))" +%Y-%m-%dT%H:%M:%SZ)" '.createdAt = $t' "$c/pr.json" >"$c/pr.new"
	fi
	mv "$c/pr.new" "$c/pr.json"
}
RUNNING='[{"name": "package builds", "status": "IN_PROGRESS", "conclusion": null}]'

# a pull request this pass opens has no checks yet: it is young, so nothing waits
setup opened
echo "$REQUIRED_TEST" >"$WORK/opened/rules.json"
go opened
check "a pull request this pass opened, with no checks yet, opens no issue" "0" "$(count opened 'issue create')"
check "and the summary says its checks are still running" "1" "$(said opened 'the checks of the release pull request are still running')"

# a check in progress on a pull request two hours old opens no issue
setup young
pull young 42 yes "$RUNNING"
age young 2
go young
check "a check in progress on a pull request two hours old opens no issue" "0" "$(count young 'issue create')"
check "and the summary says its checks are still running" "1" "$(said young 'the checks of the release pull request are still running')"

# a check in progress on a pull request 25 hours old keeps the issue open, and names it
setup oldrun
pull oldrun 42 yes "$RUNNING"
echo "$BOT_ISSUE" >"$WORK/oldrun/issues.json"
age oldrun 25
go oldrun
check "a check in progress on a pull request 25 hours old keeps the issue open" "0" "$(count oldrun 'issue close')"
check "and the issue names that check" "1" "$(count oldrun 'issue edit 9 .*package builds (not finished)')"

# a required check that never ran on a pull request 25 hours old keeps the issue open, and names it
setup oldnever
pull oldnever 42 yes '[]'
echo "$REQUIRED_TEST" >"$WORK/oldnever/rules.json"
echo "$BOT_ISSUE" >"$WORK/oldnever/issues.json"
age oldnever 25
go oldnever
check "a required check that never ran on a pull request 25 hours old keeps the issue open" "0" "$(count oldnever 'issue close')"
check "and the issue names that check" "1" "$(count oldnever 'issue edit 9 .*test (has not run)')"

# a pull request of unreadable age is old: a check in progress on it is a wait
setup undatedrun
pull undatedrun 42 yes "$RUNNING"
echo "$BOT_ISSUE" >"$WORK/undatedrun/issues.json"
age undatedrun unreadable
go undatedrun
check "a check in progress on a pull request of unreadable age keeps the issue open" "1" "$(count undatedrun 'issue edit 9 .*package builds (not finished)')"

# a check that failed is a wait at any age
setup failyoung
pull failyoung 42 yes '[{"name": "secret scan", "status": "COMPLETED", "conclusion": "FAILURE"}]'
echo "$BOT_ISSUE" >"$WORK/failyoung/issues.json"
age failyoung 1
go failyoung
check "a check that failed on a pull request one hour old keeps the issue open" "1" "$(count failyoung 'issue edit 9 .*secret scan (failure)')"

finish
