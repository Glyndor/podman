#!/usr/bin/env bash
#
# The notes of a release, written to a file in the shape of the organisation's release-notes standard: an
# opening paragraph on the release, the sections a user of the product notices (breaking changes, new, fixed,
# packaging), and a folded list of every change of the release, each with its pull request. The notes are published as
# they are, so every commit subject is text: nothing of it is evaluated or expanded, and what could make HTML, a link or
# a mention is written as an entity.
#
# It reads the repository in the current directory, which must hold the tags. The release is named by the environment:
#
#   TAG                          the release, vX.Y.Z or vX.Y.Z+rN (the form release.yml checks)
#   SHA                          the commit of the release, 40 lowercase hexadecimal digits
#   PODMAN, NETAVARK, AARDVARK   the versions of the three projects the release packages
#
# The previous release is the highest vX.Y.Z or vX.Y.Z+rN tag that is an ancestor of SHA and is not TAG, compared as
# versions: revision 10 comes after revision 9. With none, the notes are the opening paragraph alone.
#
# The file is written only when every step has worked: the notes go to a temporary file beside it, which is renamed
# over it at the end. A missing or invalid variable, a git command that fails, or a commit that cannot be read ends with
# 1 and an ::error:: line on standard error, and leaves no file behind: a file of an earlier run is removed first.
#
# Usage: TAG=... SHA=... PODMAN=... NETAVARK=... AARDVARK=... scripts/release/release-notes.sh <file>
# Exit 0 when the file is written, 1 when it is not, 2 for a usage error.

set -euo pipefail
export LC_ALL=C.UTF-8

vre='^v([0-9]+)\.([0-9]+)\.([0-9]+)(\+r([0-9]+))?$'
sre='^[0-9a-f]{40}$'
vers='^[A-Za-z0-9.+_-]+$'
ccre='^([a-z]+)(\(([^()]*)\))?(!)?: (.*)$'
prre='^(.*) \(#([0-9]+)\)$'
repo="https://github.com/Glyndor/podman"

fail() { echo "::error::$*" >&2; exit 1; }

[ "$#" -eq 1 ] || { echo "usage: TAG=... SHA=... PODMAN=... NETAVARK=... AARDVARK=... release-notes.sh <file>" >&2; exit 2; }
out_file="$1"
rm -f -- "$out_file"
for name in TAG SHA PODMAN NETAVARK AARDVARK; do
	[ -n "${!name+set}" ] || fail "$name is not set: no notes are written"
done
[[ "$TAG" =~ $vre ]] || fail "the tag '$TAG' is not vX.Y.Z or vX.Y.Z+rN: no notes are written"
revision="${BASH_REMATCH[5]}"
[[ "$SHA" =~ $sre ]] || fail "the commit '$SHA' is not a full commit id: no notes are written"
for name in PODMAN NETAVARK AARDVARK; do
	[[ "${!name}" =~ $vers ]] || fail "$name is '${!name}', not a version: no notes are written"
done
git cat-file -e "$SHA^{commit}" 2> /dev/null || fail "the commit $SHA is not in this repository: no notes are written"

# vkey <tag>: a key that sorts release tags by version. The plain release comes before its revisions, and revision 10
# comes after revision 9.
vkey() {
	[[ "$1" =~ $vre ]] || return 1
	local rev=0
	[ -z "${BASH_REMATCH[5]}" ] || rev=$((10#${BASH_REMATCH[5]} + 1))
	printf '%012d%012d%012d%012d\n' "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[2]}))" "$((10#${BASH_REMATCH[3]}))" "$rev"
}

# enc <tag>: the tag as a compare link wants it, with + written as %2B
enc() { local s="$1"; printf '%s' "${s//+/%2B}"; }

# neutral <text>: the text as markdown that cannot make markup of its own. Backticks are kept when they pair up; an odd
# number of them is written as entities. Ampersands go first, so the entities written after them stay as written.
neutral() {
	local t="$1" bare="${1//\`/}" ticks
	ticks=$(( ${#t} - ${#bare} ))
	t="${t//&/\&amp;}"
	if [ $(( ticks % 2 )) -eq 1 ]; then t="${t//\`/\&#96;}"; fi
	t="${t//</\&lt;}"
	t="${t//>/\&gt;}"
	t="${t//\[/\&#91;}"
	t="${t//]/\&#93;}"
	t="${t//@/\&#64;}"
	printf '%s' "$t"
}

previous=""
previous_key=""
tags="$(git tag --list 'v*')" || fail "the tags cannot be listed: no notes are written"
while IFS= read -r candidate; do
	key="$(vkey "$candidate")" || continue
	[ "$candidate" != "$TAG" ] || continue
	rc=0
	git merge-base --is-ancestor "refs/tags/$candidate" "$SHA" || rc=$?
	[ "$rc" -ne 1 ] || continue
	[ "$rc" -eq 0 ] || fail "$candidate cannot be compared with $SHA: no notes are written"
	if [ -z "$previous_key" ] || [[ "$key" > "$previous_key" ]]; then
		previous="$candidate"
		previous_key="$key"
	fi
done <<< "$tags"

if [ -n "$revision" ]; then
	how="rebuilt as revision $revision of $PODMAN, each built from its upstream tag"
else
	how="each built from its upstream tag"
fi
opening="Podman $PODMAN with netavark $NETAVARK and aardvark-dns $AARDVARK, $how, as .deb packages built on Debian 13 and as rpm packages built on each distribution. The tag signatures were verified against the keys in containers/release-keys, and each package was installed and run before signing."

out="$opening"$'\n'
if [ -n "$previous" ]; then
	subjects="$(git log --no-merges --format=%s "$previous..$SHA")" || fail "the commits from $previous to $SHA cannot be read: no notes are written"
	hashes="$(git log --no-merges --format=%h "$previous..$SHA")" || fail "the commits from $previous to $SHA cannot be read: no notes are written"
	subject_lines=(); hash_lines=()
	if [ -n "$subjects" ]; then
		mapfile -t subject_lines <<< "$subjects"
		mapfile -t hash_lines <<< "$hashes"
	fi
	[ "${#hash_lines[@]}" -eq "${#subject_lines[@]}" ] || fail "the subjects and the hashes of $previous..$SHA do not match: no notes are written"
	total="${#subject_lines[@]}"

	order=(Features Fixes Documentation Refactors Tests CI Dependencies Performance Chores Other)
	declare -A block=() count=()
	breaking=(); new=(); fixed=(); packaging=()
	for i in "${!subject_lines[@]}"; do
		subject="${subject_lines[i]}"
		hash="${hash_lines[i]}"
		pr=""
		if [[ "$subject" =~ $prre ]]; then
			subject="${BASH_REMATCH[1]}"
			pr="${BASH_REMATCH[2]}"
		fi
		type=""; scope=""; bang=""; text="$subject"
		if [[ "$subject" =~ $ccre ]]; then
			type="${BASH_REMATCH[1]}"
			scope="${BASH_REMATCH[3]}"
			bang="${BASH_REMATCH[4]}"
			text="${BASH_REMATCH[5]}"
		fi
		text="${text:0:200}"
		text="${text^}"
		text="$(neutral "$text")"
		if [ -n "$pr" ]; then ref="[#$pr]($repo/pull/$pr)"; else ref="$hash"; fi
		line="- $text ($ref)"

		[ -z "$bang" ] || breaking+=("$line")
		case "$type" in feat) new+=("$line") ;; fix) fixed+=("$line") ;; esac
		case "$type:$scope" in
			build:* | deps:*) packaging+=("$line") ;;
			*:images | *:deb | *:rpm | *:package) packaging+=("$line") ;;
		esac

		case "$type:$scope" in
			:*) group=Other ;;
			feat:*) group=Features ;;
			fix:*) group=Fixes ;;
			docs:*) group=Documentation ;;
			refactor:*) group=Refactors ;;
			test:*) group=Tests ;;
			ci:*) group=CI ;;
			build:* | deps:* | chore:deps) group=Dependencies ;;
			perf:*) group=Performance ;;
			*) group=Chores ;;
		esac
		block[$group]+="$line"$'\n'
		count[$group]=$(( ${count[$group]:-0} + 1 ))
	done

	# section <heading> <line>...: a level-two heading with at most six of its lines; the rest is in the folded block
	section() {
		local heading="$1" n=0 line
		shift
		if [ "$#" -eq 0 ]; then return 0; fi
		out+=$'\n'"## $heading"$'\n\n'
		for line in "$@"; do
			[ "$n" -lt 6 ] || break
			out+="$line"$'\n'
			n=$((n + 1))
		done
	}
	section "⚠️ Breaking changes" "${breaking[@]}"
	section "✨ New" "${new[@]}"
	section "🐛 Fixed" "${fixed[@]}"
	section "📦 Packaging" "${packaging[@]}"

	out+=$'\n'"<details>"$'\n'"<summary>🧾 Every change in this release ($total)</summary>"$'\n\n'
	for g in "${order[@]}"; do
		[ "${count[$g]:-0}" -gt 0 ] || continue
		out+="**$g (${count[$g]})**"$'\n'"${block[$g]}"$'\n'
	done
	out+="[Compare $previous with $TAG]($repo/compare/$(enc "$previous")...$(enc "$TAG"))"$'\n\n'"</details>"$'\n'
fi

tmp="$out_file.$$.tmp"
trap 'rm -f -- "$tmp"' EXIT
printf '%s' "$out" > "$tmp"
[ -s "$tmp" ] || fail "the notes are empty: no notes are written"
mv -f -- "$tmp" "$out_file"
