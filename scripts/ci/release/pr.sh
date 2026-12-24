#!/usr/bin/env bash
#
# The weekly release pass: it opens the pull request that carries `develop` into `main` and lets
# GitHub merge it with a merge commit when the checks the ruleset of main requires are green.
# What is not released is not a failure: the pass says what waits in one line of the job summary
# and is green. What waits for a person is written in one issue, which stays open while anything
# waits and closes when nothing does.
#
# The merge is GitHub's, not this script's: it enables auto-merge and stops. GitHub merges the
# pull request when every required check of the head commit of `develop` is green, and never
# otherwise. The script holds no list of check names for that reason: it asks the ruleset of main
# which checks are required, to say which of them have not finished or have not run. Those checks
# are a wait only on a pull request older than CHECKS_WAIT_AFTER_HOURS; younger, the pass only says
# that they are still running. A check that finished without passing is a wait at any age. When the
# rules of main cannot be read the pass stops with an error, because what waits is then not known.
#
# Only this repository's `develop` is armed. The listing keeps the pull requests whose head branch
# and head repository are this repository's `develop`, and the pull request is read again, with
# its head and base, before auto-merge is enabled: a fork can name a branch `develop`, and a branch
# name says nothing about the repository it lives in.
#
# A release pull request that a person closed is not replaced. The pass waits, says who closed it
# and when, and resumes when that pull request is reopened or the pass is started by hand with
# `force` set to true. A pull request the app itself closed holds nothing. When who closed it cannot be
# read, the pass takes it as closed by a person and keeps the hold.
#
# Two tokens, and each one does only its own work: the app's installation token opens the pull
# request and enables auto-merge, and the job's own token writes the issue that says what waits
# for a person. The app holds no permission on issues, and the job's token holds no permission on
# the pull request.
#
# Environment: GH_TOKEN (the app's installation token), ISSUE_TOKEN (the job's own token), REPO,
# FORCE (true or false, from the input `force` of a manual start). BASE (main): the branch the
# release lands on. HEAD (develop): the branch the release comes from. GITHUB_STEP_SUMMARY: where
# the pass says what it did.
set -euo pipefail
export LC_ALL=C

: "${REPO:?REPO is required}"
: "${GH_TOKEN:?GH_TOKEN is required}"
: "${ISSUE_TOKEN:?ISSUE_TOKEN is required}"
BASE="${BASE:-main}"
HEAD="${HEAD:-develop}"
FORCE="${FORCE:-false}"
case "$FORCE" in
true | false) ;;
*)
	echo "::error::FORCE is $FORCE; it must be true or false"
	exit 1
	;;
esac
TITLE_ISSUE="The release pull request is waiting for a person"
TITLE_PR="chore(release): $HEAD into $BASE"
BODY_PR="Everything that has landed on \`$HEAD\` since the last release.

The weekly release pass opened this pull request and enabled auto-merge, so GitHub merges it
with a merge commit once every check \`protect-main\` requires is green."
BOT="github-actions[bot]"
APP="glyndor-podman-bot[bot]"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
PR_FIELDS="createdAt,autoMergeRequest,statusCheckRollup,headRefName,baseRefName,isCrossRepository"
# Checks take minutes; a pull request this old with unfinished required checks is stuck, so only then do they wait.
CHECKS_WAIT_AFTER_HOURS=24

# Every call to GitHub has a deadline, so a hanging one cannot use up the time of the job.
# shellcheck disable=SC2032,SC2033 # timeout runs the program, not this function, which is meant
gh() { timeout "${GH_TIMEOUT:-60}" gh "$@"; }
# The issue is written with the job's own token: the app holds no permission on issues.
# shellcheck disable=SC2032,SC2033 # timeout runs the program, not this function, which is meant
issue_gh() { GH_TOKEN="$ISSUE_TOKEN" timeout "${GH_TIMEOUT:-60}" gh "$@"; }

say() { printf 'release-pr: %s\n' "$*"; }
note() { printf '%s\n' "$*" >>"$SUMMARY"; }
# The age of a pull request changes every week, so a line is compared with what the comments hold
# without it: a week that says the same thing adds no comment.
age_free() { sed -E 's/ is [0-9]+ day\(s\) old/ is old/' <<<"$1"; }
# Whether a pull request has auto-merge on, as GitHub reports it. Only an object with the time it was
# enabled is a yes: null, a field of another shape or a pull request that cannot be read are all a no.
auto_on() {
	jq -r 'if (.autoMergeRequest | type) == "object" and (.autoMergeRequest.enabledAt // null) != null then "yes" else "no" end' \
		<<<"$1" 2>/dev/null || echo no
}

# What waits for a person is written in one issue, with the same title every week: the issue is
# updated and not duplicated. The body says what waits now, with its age, and is rewritten every
# pass. A comment is added only for a line that the comments do not hold yet. Only what the bot
# wrote itself counts as already said: anyone with write access can edit a body or a comment.
waiting() { # <line>...
	local issues issue number written line
	local -a new=()
	issues="$(issue_gh api --paginate "repos/$REPO/issues?state=all&creator=github-actions%5Bbot%5D&per_page=100" \
		--jq '.[] | select(.pull_request == null)' | jq -cs .)"
	issue="$(jq -c --arg t "$TITLE_ISSUE" --arg b "$BOT" \
		'[.[] | select(.title == $t and .user.login == $b)] | max_by(.number) // empty' <<<"$issues")"
	if [ -z "$issue" ]; then
		issue_gh issue create -R "$REPO" --title "$TITLE_ISSUE" --label type:bug --label area:ci \
			--body "$(printf '%s\n' "$@")" >/dev/null </dev/null
		return 0
	fi
	number="$(jq -r .number <<<"$issue")"
	written="$(issue_gh api --paginate "repos/$REPO/issues/$number/comments?per_page=100" \
		--jq ".[] | select(.user.login == \"$BOT\" and .updated_at == .created_at) | .body")"
	# A failure nobody has been told about reopens the issue, however it was closed.
	[ "$(jq -r .state <<<"$issue")" = open ] || issue_gh issue reopen "$number" -R "$REPO" >/dev/null </dev/null
	issue_gh issue edit "$number" -R "$REPO" --body "$(printf '%s\n' "$@")" >/dev/null </dev/null
	for line in "$@"; do
		grep -qF -- "$(age_free "$line")" <<<"$(age_free "$written")" || new+=("- $line")
	done
	[ "${#new[@]}" -gt 0 ] || return 0
	issue_gh issue comment "$number" -R "$REPO" --body "$(printf '%s\n' "${new[@]}")" >/dev/null </dev/null
}

# Nothing waits for a person any more: the issue that says so is closed, so nobody reads a
# stale one.
settled() {
	local issues issue number
	issues="$(issue_gh api --paginate "repos/$REPO/issues?state=all&creator=github-actions%5Bbot%5D&per_page=100" \
		--jq '.[] | select(.pull_request == null)' | jq -cs .)"
	issue="$(jq -c --arg t "$TITLE_ISSUE" --arg b "$BOT" \
		'[.[] | select(.title == $t and .user.login == $b)] | max_by(.number) // empty' <<<"$issues")"
	[ -n "$issue" ] || return 0
	[ "$(jq -r .state <<<"$issue")" = open ] || return 0
	number="$(jq -r .number <<<"$issue")"
	issue_gh issue close "$number" -R "$REPO" --reason not_planned >/dev/null </dev/null
}

# A release pull request that a person closed after the last release was merged holds the pass:
# it is not replaced by a new one, and the issue says who closed it and when. A pull request the
# app closed holds nothing, and neither does one closed before the last release was merged.
hold=""
closed_hold() {
	local closed last row number closer
	closed="$(gh api --paginate "repos/$REPO/pulls?state=closed&base=$BASE&per_page=100" \
		| jq -cs --arg h "$HEAD" --arg r "$REPO" '[.[][] | select(.head.ref == $h and .head.repo.full_name == $r)]')"
	last="$(jq -r '[.[] | .merged_at // empty] | max // ""' <<<"$closed")"
	row="$(jq -c --arg m "$last" \
		'[.[] | select(.merged_at == null and (.closed_at // "") > $m)] | max_by(.closed_at) // empty | {number, closed_at}' \
		<<<"$closed")"
	[ -n "$row" ] || return 0
	number="$(jq -r .number <<<"$row")"
	# Read with the app's token: the events of a public repository are open to any token. A read that fails
	# does not release the hold: the pull request was closed, and by whom is not known.
	if ! closer="$(gh api --paginate "repos/$REPO/issues/$number/events?per_page=100" \
		| jq -rs '[.[][] | select(.event == "closed") | .actor.login] | last // "an unknown user"')" ||
		[ -z "$closer" ]; then
		closer="an unknown user"
		say "who closed the release pull request #$number could not be read; it is taken as closed by a person"
		note "who closed the release pull request #$number could not be read; it is taken as closed by a person"
	fi
	[ "$closer" = "$APP" ] && return 0
	hold="the release pull request #$number was closed by $closer on $(jq -r .closed_at <<<"$row"); the release waits for a person: it resumes when that pull request is reopened or the pass is started by hand with force: true"
}

# --- the pass --------------------------------------------------------------------

# The commits HEAD has that BASE does not: what the release would carry. A count that cannot be
# read stops the pass: it is neither "nothing to release" nor "something to release".
if ! ahead="$(gh api "repos/$REPO/compare/$BASE...$HEAD" --jq '.ahead_by')"; then
	echo "::error::the comparison of $BASE and $HEAD could not be read"
	exit 1
fi
if ! [[ "$ahead" =~ ^[0-9]+$ ]]; then
	echo "::error::the comparison of $BASE and $HEAD could not be read: $ahead"
	exit 1
fi
if [ "$ahead" -eq 0 ]; then
	say "$HEAD is not ahead of $BASE; there is nothing to release"
	note "$HEAD is not ahead of $BASE; there is nothing to release"
	settled
	exit 0
fi

# The open release pull request, whose head is HEAD in this repository. A fork can name a branch
# HEAD too, and the branch name alone says nothing about the repository it lives in.
if ! number="$(gh api --paginate "repos/$REPO/pulls?state=open&base=$BASE&per_page=100" \
	| jq -cs --arg h "$HEAD" --arg r "$REPO" '[.[][] | select(.head.ref == $h and .head.repo.full_name == $r)] | .[0].number // empty')"; then
	echo "::error::the open pull requests of $REPO could not be read"
	exit 1
fi
if [ -z "$number" ]; then
	[ "$FORCE" = true ] || closed_hold
	if [ -n "$hold" ]; then
		say "$hold"
		note "$hold"
		waiting "$hold"
		exit 0
	fi
	if ! number="$(gh api -X POST "repos/$REPO/pulls" -f title="$TITLE_PR" -f head="$HEAD" \
		-f base="$BASE" -f body="$BODY_PR" --jq .number)"; then
		echo "::error::the release pull request could not be opened"
		exit 1
	fi
	say "the release pull request #$number was opened"
	note "the release pull request #$number was opened; its checks run without an approval"
fi

# The pull request itself, read again: it must be this repository's HEAD into BASE before anything is
# done to it.
if ! pr="$(gh pr view "$number" -R "$REPO" --json "$PR_FIELDS")"; then
	echo "::error::the release pull request #$number could not be read"
	exit 1
fi
if [ "$(jq -r --arg h "$HEAD" --arg b "$BASE" \
	'if .isCrossRepository == false and .headRefName == $h and .baseRefName == $b then "yes" else "no" end' <<<"$pr")" != yes ]; then
	say "the release pull request #$number does not come from $REPO/$HEAD into $BASE; it is left alone"
	note "the release pull request #$number does not come from $REPO/$HEAD into $BASE; it is left alone"
	exit 1
fi

# Auto-merge is the merge: GitHub merges the pull request when every required check of the head
# of HEAD is green, and never otherwise. A refusal is what waits for a person. Anything but a yes
# from auto_on is taken as not enabled, so the call is made.
auto="no"
if [ "$(auto_on "$pr")" = yes ]; then
	auto="yes"
else
	if gh pr merge "$number" -R "$REPO" --auto --merge >/dev/null </dev/null; then
		# Asked again of the pull request itself: the exit status of the call is not the answer.
		if ! pr="$(gh pr view "$number" -R "$REPO" --json "$PR_FIELDS")"; then
			echo "::error::the release pull request #$number could not be read again; whether auto-merge is on is not known"
			exit 1
		fi
		if [ "$(auto_on "$pr")" = yes ]; then
			auto="yes"
			say "auto-merge is enabled on the release pull request #$number"
		else
			say "auto-merge is not on the release pull request #$number, although GitHub accepted the call"
			note "auto-merge is not on the release pull request #$number, although GitHub accepted the call"
		fi
	else
		say "GitHub refused to enable auto-merge on the release pull request #$number"
	fi
fi

# The checks that did not succeed. A check that has not finished is not a failure: it is a wait,
# below. A name is cut of control characters and kept to 120 characters: the same expression as the
# title of a Dependabot pull request in scripts/ci/dependabot/merge.sh, with a shorter cap, so a
# check cannot write a line of its own into the issue. The required checks of the ruleset are cut the same way,
# in the program below; the comparison with the rollup stays on the raw name.
failed="$(jq -r '[.statusCheckRollup[]?
	| (.conclusion // .state // "") as $c
	| (.status // "") as $s
	| (($s | ascii_downcase) == "" or ($s | ascii_downcase) == "completed") as $finished
	| select($finished and ($c | ascii_downcase) != "success" and ($c | ascii_downcase) != "skipped"
		and ($c | ascii_downcase) != "neutral" and ($c | ascii_downcase) != "pending")
	| "\((.name // .context // "a check") | gsub("[[:cntrl:]]"; "") | .[0:120]) (\($c | ascii_downcase))"] | join(", ")' <<<"$pr")"

# The required checks of main, read from its ruleset. A required check that has not run at all is
# a wait, and so is one that has not finished, or a check that runs and has not finished.
if ! required="$(gh api "repos/$REPO/rules/branches/$BASE" \
	| jq -c '[.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | unique')" ||
	[ -z "$required" ]; then
	echo "::error::the rules of $BASE could not be read; what waits for a person is not known"
	exit 1
fi
pending="$(jq -r --argjson req "$required" '
	def unfinished: (((.status // "") | ascii_downcase) as $s | $s != "" and $s != "completed")
		or (((.state // "") | ascii_downcase) == "pending");
	# A name is shown cut of control characters and kept to 120 characters, whoever wrote it: a check of the
	# pull request or a required check of the ruleset.
	def shown: gsub("[[:cntrl:]]"; "") | .[0:120];
	. as $pr
	| ([ $req[] as $c
		| ([$pr.statusCheckRollup[]? | select((.name // .context) == $c)]) as $hits
		| if ($hits | length) == 0 then "\($c | shown) (has not run)"
		  elif any($hits[]; unfinished) then "\($c | shown) (not finished)"
		  else empty end ]
	   + [ $pr.statusCheckRollup[]? | select(unfinished)
		| "\((.name // .context // "a check") | shown) (not finished)" ])
	| unique | join(", ")' <<<"$pr")"

# What waits for a person: a check that did not succeed, a wait for checks, and an auto-merge GitHub
# refused. The age of the pull request says how long it has been waiting; a date that cannot be read
# is said to be of an unknown age, and counts as old. A check that has not finished or has not run is
# a wait only past CHECKS_WAIT_AFTER_HOURS: younger, the pass says so and opens no issue for it. A check
# that finished without passing is a wait at any age.
created="$(date -u -d "$(jq -r .createdAt <<<"$pr")" +%s 2>/dev/null)" || created=""
young=no
if [ -n "$created" ] && (( $(date -u +%s) - created < CHECKS_WAIT_AFTER_HOURS * 3600 )); then
	young=yes
fi
waits=()
if [ -n "$failed" ]; then
	if [ -n "$created" ]; then
		days="$(( ($(date -u +%s) - created) / 86400 ))"
		waits+=("the release pull request #$number is $days day(s) old and these checks did not succeed: $failed")
	else
		waits+=("the release pull request #$number is of an age that could not be read and these checks did not succeed: $failed")
	fi
fi
if [ -n "$pending" ]; then
	if [ "$young" = yes ]; then
		say "the checks of the release pull request are still running"
		note "the checks of the release pull request are still running"
	else
		waits+=("the release pull request #$number waits for checks: $pending")
	fi
fi
if [ "$auto" = no ]; then
	waits+=("the release pull request #$number has no auto-merge: GitHub refused to enable it")
fi
if [ "${#waits[@]}" -gt 0 ]; then
	waiting "${waits[@]}"
	say "the release pull request #$number waits: ${waits[*]}"
	note "the release pull request #$number waits for a person: ${waits[*]}"
else
	settled
	say "the release pull request #$number waits for nothing"
	note "the release pull request #$number waits for nothing"
fi
