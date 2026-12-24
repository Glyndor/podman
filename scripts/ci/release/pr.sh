#!/usr/bin/env bash
#
# The weekly release pass: it opens the pull request that carries `develop` into `main` and lets
# GitHub merge it with a merge commit when the checks the ruleset of main requires are green.
# What is not released is not a failure: the pass says what waits in one line of the job summary
# and is green.
#
# The merge is GitHub's, not this script's: it enables auto-merge and stops. GitHub merges the
# pull request when every required check of the head commit of `develop` is green, and never
# otherwise. The script holds no list of check names for that reason. What it says about the
# checks of a pull request it reads from the pull request itself.
#
# Two tokens, and each one does only its own work: the app's installation token opens the pull
# request and enables auto-merge, and the job's own token writes the issue that says what waits
# for a person. The app holds no permission on issues, and the job's token holds no permission on
# the pull request.
#
# Environment: GH_TOKEN (the app's installation token), ISSUE_TOKEN (the job's own token) and
# REPO. BASE (main): the branch the release lands on. HEAD (develop): the branch the release
# comes from. GITHUB_STEP_SUMMARY: where the pass says what it did.
set -euo pipefail
export LC_ALL=C

: "${REPO:?REPO is required}"
: "${GH_TOKEN:?GH_TOKEN is required}"
: "${ISSUE_TOKEN:?ISSUE_TOKEN is required}"
BASE="${BASE:-main}"
HEAD="${HEAD:-develop}"
TITLE_ISSUE="The release pull request is waiting for a person"
TITLE_PR="chore(release): $HEAD into $BASE"
BODY_PR="Everything that has landed on \`$HEAD\` since the last release.

The weekly release pass opened this pull request and enabled auto-merge, so GitHub merges it
with a merge commit once every check \`protect-main\` requires is green."
BOT="github-actions[bot]"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"

# Every call to GitHub has a deadline, so a hanging one cannot use up the time of the job.
# shellcheck disable=SC2032,SC2033 # timeout runs the program, not this function, which is meant
gh() { timeout "${GH_TIMEOUT:-60}" gh "$@"; }
# The issue is written with the job's own token: the app holds no permission on issues.
# shellcheck disable=SC2032,SC2033 # timeout runs the program, not this function, which is meant
issue_gh() { GH_TOKEN="$ISSUE_TOKEN" timeout "${GH_TIMEOUT:-60}" gh "$@"; }

say() { printf 'release-pr: %s\n' "$*"; }
note() { printf '%s\n' "$*" >>"$SUMMARY"; }

# What waits for a person is written in one issue, with the same title every week: the issue is
# updated and not duplicated. Only what the bot wrote itself counts as already said: anyone with
# write access can edit a body or a comment.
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
	for line in "$@"; do
		grep -qF -- "$line" <<<"$written" || new+=("- $line")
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

# --- the pass --------------------------------------------------------------------

# The commits HEAD has that BASE does not: what the release would carry.
ahead="$(gh api "repos/$REPO/compare/$BASE...$HEAD" --jq '.ahead_by')"
if [ "$ahead" -eq 0 ]; then
	say "$HEAD is not ahead of $BASE; there is nothing to release"
	note "$HEAD is not ahead of $BASE; there is nothing to release"
	settled
	exit 0
fi

# The open release pull request, if there is one.
number="$(gh pr list -R "$REPO" --state open --base "$BASE" --head "$HEAD" --json number \
	--jq '.[0].number // empty')"
if [ -z "$number" ]; then
	number="$(gh api -X POST "repos/$REPO/pulls" -f title="$TITLE_PR" -f head="$HEAD" \
		-f base="$BASE" -f body="$BODY_PR" --jq .number)"
	say "the release pull request #$number was opened"
	note "the release pull request #$number was opened; its checks run without an approval"
fi

# The pull request itself: how old it is, whether auto-merge is on it, and what its checks say.
pr="$(gh pr view "$number" -R "$REPO" --json createdAt,autoMergeRequest,statusCheckRollup)"

# Auto-merge is the merge: GitHub merges the pull request when every required check of the head
# of HEAD is green, and never otherwise. A refusal is what waits for a person.
auto="yes"
if [ "$(jq -r 'if (.autoMergeRequest.enabledAt // null) == null then "no" else "yes" end' <<<"$pr")" = no ]; then
	auto="no"
	if gh pr merge "$number" -R "$REPO" --auto --merge >/dev/null </dev/null; then
		auto="yes"
		say "auto-merge is enabled on the release pull request #$number"
	else
		say "GitHub refused to enable auto-merge on the release pull request #$number"
	fi
fi

# The checks that did not succeed. The ones still running are not a failure: GitHub waits for
# them by itself, and only a red check needs a person.
failed="$(jq -r '[.statusCheckRollup[]?
	| (.conclusion // .state // "") as $c
	| (.status // "") as $s
	| (($s | ascii_downcase) == "" or ($s | ascii_downcase) == "completed") as $finished
	| select($finished and ($c | ascii_downcase) != "success" and ($c | ascii_downcase) != "skipped"
		and ($c | ascii_downcase) != "neutral")
	| "\(.name // .context // "a check") (\($c | ascii_downcase))"] | join(", ")' <<<"$pr")"

# What waits for a person: a check that did not succeed, and an auto-merge GitHub refused. The
# age of the pull request says how long it has been waiting. A date that cannot be read is read
# as now, and the pull request is then reported as new.
waits=()
if [ -n "$failed" ]; then
	created="$(date -u -d "$(jq -r .createdAt <<<"$pr")" +%s 2>/dev/null)" || created="$(date -u +%s)"
	days="$(( ($(date -u +%s) - created) / 86400 ))"
	waits+=("the release pull request #$number is $days day(s) old and these checks did not succeed: $failed")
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
