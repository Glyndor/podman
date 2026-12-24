#!/usr/bin/env bash
#
# A release pull request that a person closed is not replaced by a new one: the pass waits, says who closed it and when,
# and resumes when it is reopened or when the pass is started by hand with `force: true`. A pull request the app closed,
# or one closed before the last release was merged, holds nothing. The stand-in for gh is in
# tests/lib/release-pr-harness.sh.
#
# Requires: bash, jq.
set -euo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=tests/lib/release-pr-harness.sh
. "$HERE/tests/lib/release-pr-harness.sh"
harness_init

# closed <case> <number> <merged at or null> <closed at> <login>: a closed pull request of the case, and who closed it.
closed() {
	local c="$WORK/$1"
	jq -n --argjson n "$2" --arg m "$3" --arg d "$4" \
		'[{number: $n, merged_at: (if $m == "null" then null else $m end), closed_at: $d, head: {ref: "develop", repo: {full_name: "o/r"}}}]' >"$c/pulls_closed.json"
	jq -n --arg l "$5" '[{event: "closed", actor: {login: $l}}]' >"$c/events.json"
}

# --- a person closed it, and nothing was merged since -------------------------------
setup person
closed person 17 null 2026-12-10T10:00:00Z alice
go person
check "no new release pull request is opened" "0" "$(count person 'POST repos/o/r/pulls')"
check "and no auto-merge is enabled" "0" "$(count person 'pr merge')"
check "the issue says who closed it and when" "1" "$(count person 'closed by alice on 2026-12-10T10:00:00Z')"
check "and says the release resumes when it is reopened or started by hand with force" "1" \
	"$(count person 'force: true')"

# --- the app closed it: it holds nothing ---------------------------------------------
setup botclosed
closed botclosed 17 null 2026-12-10T10:00:00Z 'glyndor-podman-bot[bot]'
go botclosed
check "a pull request the app closed does not hold the pass" "1" "$(count botclosed 'POST repos/o/r/pulls')"

# --- it was closed before the last release was merged: it holds nothing ----------------
setup older
jq -n '[{number: 17, merged_at: null, closed_at: "2026-12-10T10:00:00Z", head: {ref: "develop", repo: {full_name: "o/r"}}},
	{number: 16, merged_at: "2026-12-11T09:00:00Z", closed_at: "2026-12-11T09:00:00Z", head: {ref: "develop", repo: {full_name: "o/r"}}}]' \
	>"$WORK/older/pulls_closed.json"
echo '[{"event": "closed", "actor": {"login": "alice"}}]' >"$WORK/older/events.json"
go older
check "a pull request closed before the last merge does not hold the pass" "1" "$(count older 'POST repos/o/r/pulls')"

# --- who closed it cannot be read: the hold stands, and the pass says so -------------
setup unreadable
closed unreadable 17 null 2026-12-10T10:00:00Z alice
touch "$WORK/unreadable/refuse-events"
go unreadable
check "no new release pull request is opened when who closed it cannot be read" "0" "$(count unreadable 'POST repos/o/r/pulls')"
check "and no auto-merge is enabled" "0" "$(count unreadable 'pr merge')"
check "the issue says it was closed by an unknown user" "1" "$(count unreadable 'closed by an unknown user on 2026-12-10T10:00:00Z')"
check "the output says who closed it could not be read" "1" \
	"$(grep -c -- 'who closed the release pull request #17 could not be read' "$WORK/unreadable/out" || true)"
check "and the pass exits 0" "0" "$(code unreadable)"

# --- the events are read and list no close: the default is an unknown user ----------
# A pin of what held before: a read that lists no close holds as an unknown user (the refuse-events case discriminates the guard).
setup noevent
closed noevent 17 null 2026-12-10T10:00:00Z alice
echo '[]' >"$WORK/noevent/events.json"
go noevent
check "no new release pull request is opened when no close is listed" "0" "$(count noevent 'POST repos/o/r/pulls')"
check "the issue says it was closed by an unknown user" "1" "$(count noevent 'closed by an unknown user')"

# --- started by hand with force: true, it opens the pull request anyway --------------
setup forced
closed forced 17 null 2026-12-10T10:00:00Z alice
FORCE_VALUE=true go forced
check "force true opens the release pull request" "1" "$(count forced 'POST repos/o/r/pulls')"

# --- the input of force is exactly true or false -----------------------------------
setup badforce
FORCE_VALUE=yes go badforce
check "any other value of force stops the pass" "1" "$(code badforce)"
check "and it writes nothing" "0" "$(grep -c -- '| ' "$WORK/badforce/done" || true)"

finish
