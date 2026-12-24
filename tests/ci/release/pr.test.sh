#!/usr/bin/env bash
#
# The weekly release pass, one case per situation: develop not ahead of main, no release pull request yet, one that is
# open with auto-merge on or off, a pull request from a fork or one this repository's develop does not own, auto-merge read
# back from GitHub, and a comparison that cannot be read. The issue of what waits is in pr-issue.test.sh; a pull request a
# person closed is in pr-hold.test.sh. The stand-in for gh is in tests/lib/release-pr-harness.sh.
#
# Requires: bash, jq.
set -euo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=tests/lib/release-pr-harness.sh
. "$HERE/tests/lib/release-pr-harness.sh"
harness_init

# --- develop is not ahead of main ------------------------------------------------
setup plain
echo '{"ahead_by": 0}' >"$WORK/plain/compare.json"
echo '[{"number": 9, "title": "The release pull request is waiting for a person", "user": {"login": "github-actions[bot]"}, "state": "open", "body": "x"}]' >"$WORK/plain/issues.json"
go plain
check "develop is not ahead of main: no pull request is opened" "0" "$(count plain 'POST repos/o/r/pulls')"
check "and no auto-merge is enabled" "0" "$(count plain 'pr merge')"
check "the summary says there is nothing to release" "1" "$(said plain 'develop is not ahead of main')"
check "and the issue of what waits is closed" "1" "$(count plain 'issue close 9')"

# --- a comparison that cannot be read stops the pass -------------------------------
setup unreadable
echo '{"ahead_by": null}' >"$WORK/unreadable/compare.json"
go unreadable
check "a comparison that is not a number stops the pass with an error" "1" "$(code unreadable)"
check "and it opens no pull request" "0" "$(count unreadable 'POST repos/o/r/pulls')"
check "and it enables no auto-merge" "0" "$(count unreadable 'pr merge')"
check "the output says the comparison could not be read" "1" "$(grep -c 'could not be read' "$WORK/unreadable/out")"

# --- there is no release pull request yet -----------------------------------------
setup open
go open
check "the release pull request is opened" "1" "$(count open 'POST repos/o/r/pulls -f title=chore[(]release[)]: develop into main -f head=develop -f base=main')"
check "and auto-merge is enabled on it" "1" "$(count open 'pr merge 42 -R o/r --auto --merge')"
check "with the token of the app" "1" "$(count open 'pr merge 42 -R o/r --auto --merge | app-token')"
check "and nothing waits for a person" "0" "$(count open 'issue create')"

# --- a pull request from a fork whose branch is named develop is ignored ---------------
setup fork
printf '[{"number": 7, "head": {"ref": "develop", "repo": {"full_name": "someone/fork"}}}]\n' >"$WORK/fork/pulls_open.json"
go fork
check "the fork's pull request is not armed with auto-merge" "0" "$(count fork 'pr merge 7 ')"
check "and the release pull request is opened instead" "1" "$(count fork 'POST repos/o/r/pulls')"

# --- the pull request read again before it is armed: its head is not this repository's develop -----
setup reread
pull reread 42 no
jq '.isCrossRepository = true' "$WORK/reread/pr.json" >"$WORK/reread/pr.new" && mv "$WORK/reread/pr.new" "$WORK/reread/pr.json"
go reread
check "a pull request that GitHub reports as cross-repository is not armed" "0" "$(count reread 'pr merge')"
check "and the pass exits with an error and says why" "1 1" "$(code reread) $(said reread 'does not come from o/r/develop')"

# --- there is one, and auto-merge is not on it -------------------------------------
setup armed
pull armed 42 no
go armed
check "auto-merge is enabled on the release pull request that was open" "1" "$(count armed 'pr merge 42 -R o/r --auto --merge')"

# --- auto-merge that GitHub accepts but does not turn on is not reported as on -----------
setup silent
pull silent 42 no
touch "$WORK/silent/silent"
go silent
check "the call to enable auto-merge was made" "1" "$(count silent 'pr merge 42 -R o/r --auto --merge')"
check "and the pass reads back that it is not on" "1" "$(said silent 'although GitHub accepted the call')"
check "the issue says the pull request has no auto-merge" "1" "$(count silent 'has no auto-merge')"

# --- there is one, and auto-merge is already on it ---------------------------------
setup green
pull green 42 yes '[{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"}]'
echo '[{"number": 9, "title": "The release pull request is waiting for a person", "user": {"login": "github-actions[bot]"}, "state": "open", "body": "x"}]' >"$WORK/green/issues.json"
go green
check "auto-merge that is already on is left alone" "0" "$(count green 'pr merge')"
check "and nothing waits for a person" "0" "$(count green 'issue create')"
check "the summary says so" "1" "$(said green 'waits for nothing')"
check "and the issue of what waits is closed" "1" "$(count green 'issue close 9')"

# --- a check that did not succeed --------------------------------------------------
setup red
pull red 42 yes '[{"name": "secret scan", "status": "COMPLETED", "conclusion": "FAILURE"},
	{"name": "test", "status": "COMPLETED", "conclusion": "SUCCESS"},
	{"name": "package builds", "status": "IN_PROGRESS", "conclusion": null}]'
go red
check "the issue of what waits is opened" "1" "$(count red 'issue create -R o/r --title The release pull request is waiting for a person')"
check "it names the check that did not succeed" "1" "$(count red 'secret scan (failure)')"
check "and not as a failure the check that is still running" "0" "$(count red 'package builds (failure)')"
check "it says how old the pull request is" "1" "$(count red "is $(days 2026-01-01T00:00:00Z) day(s) old")"
check "and it is written with the token of the job" "1" "$(count red 'issue create -R o/r --title The release pull request is waiting for a person.* | job-token')"
check "and the pull request was read with the token of the app" "1" "$(count red 'pr view 42 -R o/r.* | app-token')"

# --- auto-merge that cannot be read as on is not taken as on -----------------------------
setup automalformed
pull automalformed 42 no
jq '.autoMergeRequest = "yes"' "$WORK/automalformed/pr.json" >"$WORK/automalformed/pr.new" && mv "$WORK/automalformed/pr.new" "$WORK/automalformed/pr.json"
go automalformed
check "a field that is not an object is not read as on: the call to enable auto-merge is made once" "1" \
	"$(count automalformed 'pr merge 42 -R o/r --auto --merge')"
check "and the pass reads back that it is on" "1" \
	"$(grep -c -- 'auto-merge is enabled on the release pull request' "$WORK/automalformed/out" || true)"

# --- auto-merge that GitHub accepts but whose field cannot be read is not closed as nothing waits ---
setup autounreadable
pull autounreadable 42 no
jq '.autoMergeRequest = "yes"' "$WORK/autounreadable/pr.json" >"$WORK/autounreadable/pr.new" && mv "$WORK/autounreadable/pr.new" "$WORK/autounreadable/pr.json"
touch "$WORK/autounreadable/silent"
echo '[{"number": 9, "title": "The release pull request is waiting for a person", "user": {"login": "github-actions[bot]"}, "state": "open", "body": "x"}]' >"$WORK/autounreadable/issues.json"
go autounreadable
check "the pass says auto-merge is not read back as on, although GitHub accepted the call" "1" \
	"$(said autounreadable 'auto-merge is not on the release pull request #42, although GitHub accepted the call')"
check "and the issue of what waits is not closed" "0" "$(count autounreadable 'issue close')"
check "and a field of another shape is read as no, with no error of the reader in the output" "0" "$(grep -c '^jq' "$WORK/autounreadable/out" || true)"

# --- the rules of main cannot be read: the pass stops and says so -------------------
setup norules
pull norules 42 yes
touch "$WORK/norules/refuse-rules"
echo '[{"number": 9, "title": "The release pull request is waiting for a person", "user": {"login": "github-actions[bot]"}, "state": "open", "body": "x"}]' >"$WORK/norules/issues.json"
go norules
check "the pass exits with an error" "1" "$(code norules)"
check "the output says the rules of main could not be read" "1" \
	"$(grep -c -F -- '::error::the rules of main could not be read; what waits for a person is not known' "$WORK/norules/out" || true)"
check "and it does not close the issue" "0" "$(count norules 'issue close')"
check "and it does not edit the issue" "0" "$(count norules 'issue edit')"

# --- the pull request cannot be read: the pass stops and says which one, and changes nothing ----
setup unreadablepr
pull unreadablepr 42 no
rm "$WORK/unreadablepr/pr.json"
go unreadablepr
check "the pass exits with an error" "1" "$(code unreadablepr)"
check "the output names the pull request as one that could not be read" "1" \
	"$(grep -c -F -- '::error::the release pull request #42 could not be read' "$WORK/unreadablepr/out" || true)"
check "and it enables no auto-merge" "0" "$(count unreadablepr 'pr merge')"
check "and it closes no issue" "0" "$(count unreadablepr 'issue close')"

# --- the pull request is read again after auto-merge was asked for, and that read fails --------
# The harness answers every read alike, so this case puts a stand-in in front of it that fails the second read only,
# and puts the harness's stand-in back after the case.
setup readback
pull readback 42 no
mv "$WORK/bin/gh" "$WORK/gh.stand-in"
cat >"$WORK/bin/gh" <<SH
#!/usr/bin/env bash
# The stand-in of the harness, except that the second read of the pull request fails.
if [ "\$1 \$2" = "pr view" ]; then
	n=\$(( \$(cat "\$CASE/views" 2>/dev/null || echo 0) + 1 ))
	echo "\$n" >"\$CASE/views"
	[ "\$n" -lt 2 ] || { echo "gh: could not read the pull request" >&2; exit 1; }
fi
exec "$WORK/gh.stand-in" "\$@"
SH
chmod +x "$WORK/bin/gh"
go readback
mv "$WORK/gh.stand-in" "$WORK/bin/gh"
check "the pass exits with an error when the pull request cannot be read again" "1" "$(code readback)"
check "the output names it as one that could not be read again" "1" \
	"$(grep -c -F -- '::error::the release pull request #42 could not be read again' "$WORK/readback/out" || true)"
check "and it closes no issue" "0" "$(count readback 'issue close')"
check "and it edits no issue" "0" "$(count readback 'issue edit')"

# --- the rules of main answer with no body: the same end as a rules read that fails ----
setup emptyrules
pull emptyrules 42 yes
: >"$WORK/emptyrules/rules.json"
echo '[{"number": 9, "title": "The release pull request is waiting for a person", "user": {"login": "github-actions[bot]"}, "state": "open", "body": "x"}]' >"$WORK/emptyrules/issues.json"
go emptyrules
check "the pass exits with an error" "1" "$(code emptyrules)"
check "the output says the rules of main could not be read" "1" \
	"$(grep -c -F -- '::error::the rules of main could not be read; what waits for a person is not known' "$WORK/emptyrules/out" || true)"
check "and it does not close the issue" "0" "$(count emptyrules 'issue close')"
check "and it does not edit the issue" "0" "$(count emptyrules 'issue edit')"

# --- a read that fails stops the pass with an error of its own ------------------------
setup badcompare
rm "$WORK/badcompare/compare.json"
go badcompare
check "a comparison that cannot be read stops the pass with an error of the pass" "1" "$(code badcompare)"
check "and the output says so" "1" \
	"$(grep -c -F -- '::error::the comparison of main and develop could not be read' "$WORK/badcompare/out" || true)"
setup badlist
rm "$WORK/badlist/pulls_open.json"
go badlist
check "a listing of the open pull requests that cannot be read stops the pass" "1" "$(code badlist)"
check "and the output says so" "1" \
	"$(grep -c -F -- '::error::the open pull requests of o/r could not be read' "$WORK/badlist/out" || true)"

# --- the release pull request cannot be opened: the pass stops with an error of its own ---
# The harness answers the creation as a success, so this case puts a stand-in in front of it that fails that one call,
# and puts the harness's stand-in back after the case.
setup nocreate
mv "$WORK/bin/gh" "$WORK/gh.stand-in"
cat >"$WORK/bin/gh" <<SH
#!/usr/bin/env bash
# The stand-in of the harness, except that the creation of the pull request fails.
if [ "\$1 \$2" = "api -X" ]; then echo "gh: Resource not accessible by integration (HTTP 403)" >&2; exit 1; fi
exec "$WORK/gh.stand-in" "\$@"
SH
chmod +x "$WORK/bin/gh"
go nocreate
mv "$WORK/gh.stand-in" "$WORK/bin/gh"
check "a pull request that cannot be opened stops the pass with an error" "1" "$(code nocreate)"
check "the output says so" "1" "$(grep -c -F -- '::error::the release pull request could not be opened' "$WORK/nocreate/out" || true)"
check "and no auto-merge is enabled" "0" "$(count nocreate 'pr merge')"

# --- auto-merge that GitHub refuses -------------------------------------------------
setup refused
pull refused 42 no
touch "$WORK/refused/refuse"
go refused
check "a refusal of GitHub is written in the issue" "1" "$(count refused 'issue create -R o/r --title The release pull request is waiting for a person')"
check "and it says what was refused" "1" "$(count refused 'has no auto-merge')"
check "and the summary says the pull request waits" "1" "$(said refused 'waits for a person')"

finish
