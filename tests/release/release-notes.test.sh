#!/usr/bin/env bash
#
# Tests of scripts/release/release-notes.sh, which writes the notes of a release to a file, and of the two steps of
# .github/workflows/release.yml that use them: the notes are written before the reference of the tag is created, and
# gh release create takes them from that file. Each case makes a repository of its own in a temporary folder, with the
# tags and the commits it needs, and runs the script there with only the variables of a release.
# The commit subjects written in single quotes carry $ and backticks on purpose: they are text the script must not expand.
# shellcheck disable=SC2016
set -u

HERE="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$HERE/scripts/release/release-notes.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0

# The repositories of the cases read no configuration but their own: a global one may sign every commit and tag.
export GIT_CONFIG_GLOBAL="$WORK/gitconfig" GIT_CONFIG_NOSYSTEM=1
printf '[user]\n\tname = tester\n\temail = tester@example.invalid\n[commit]\n\tgpgsign = false\n[tag]\n\tgpgsign = false\n' > "$GIT_CONFIG_GLOBAL"

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"; fi
}

# repo <name>: an empty repository in $WORK/<name>
repo() {
	git init -q -b main "$WORK/$1"
}

# commit <name> <subject>: an empty commit on the current branch; its full id is printed
commit() {
	git -C "$WORK/$1" commit -q --allow-empty -m "$2" && git -C "$WORK/$1" rev-parse HEAD
}

# notes <dir> <tag> <commit> [VAR=value...]: runs the script in <dir>, writing $WORK/out, with only the variables of a
# release of podman 6.2.1 and the ones given after; sets rc, and leaves the standard error in $WORK/err
notes() {
	local dir="$1" tag="$2" sha="$3"
	shift 3
	rm -f "$WORK/out"
	(cd "$dir" && env -i PATH="$PATH" HOME="$WORK" LC_ALL=C.UTF-8 TAG="$tag" SHA="$sha" PODMAN=v6.2.1 NETAVARK=v2.1.0 AARDVARK=v2.1.0 \
		"$@" bash "$SCRIPT" "$WORK/out" 2> "$WORK/err")
	rc=$?
}

# count <text>: how many lines of the written file contain <text>
count() { grep -F -c -- "$1" "$WORK/out" || true; }

# size: the bytes of the written file, or none when there is no file
size() { if [ -e "$WORK/out" ]; then wc -c < "$WORK/out" | tr -d ' '; else echo none; fi; }

# err <text>: how many lines of the standard error are the error line <text>
err() { grep -F -c -- "::error::$1" "$WORK/err" || true; }

# A git that fails one call the script makes, chosen by FAKE_GIT, and is the real one for the rest.
mkdir "$WORK/fake"
{ printf '#!/bin/bash\nreal=%s\n' "$(command -v git)"; cat <<'FAKE'
case "$FAKE_GIT" in
	tags) [ "$*" != "tag --list v*" ] || exit 1 ;;
	ancestor) case "$*" in *merge-base*) exit 128 ;; esac ;;
	subjects) case "$*" in *--format=%s*) exit 1 ;; esac ;;
	hashes) case "$*" in *--format=%h*) exit 1 ;; esac ;;
	extra) case "$*" in *--format=%h*) "$real" "$@" || exit 1; echo 0000000; exit 0 ;; esac ;;
esac
exec "$real" "$@"
FAKE
} > "$WORK/fake/git"
chmod +x "$WORK/fake/git"

# --- the previous release is the highest tag that is an ancestor, compared as versions -------------------------------
R="$WORK/previous"; repo previous
commit previous "chore: start" > /dev/null; git -C "$R" tag v6.2.1
commit previous "fix: first one (#1)" > /dev/null; git -C "$R" tag v6.2.1+r9
commit previous "fix: second one (#2)" > /dev/null; git -C "$R" tag v6.2.1+r10
git -C "$R" checkout -q -b side "$(git -C "$R" rev-parse v6.2.1+r9)"
commit previous "fix: side branch (#9)" > /dev/null; git -C "$R" tag v6.2.1+r12
git -C "$R" checkout -q main
head="$(commit previous "feat: third one (#3)")"; git -C "$R" tag v6.2.1+r11
notes "$R" v6.2.1+r11 "$head"
check "the previous release is +r10, not +r9 and not the tag on the side branch, and the release itself is left out" \
	"0 1 0 1 2" "$rc $(count 'compare/v6.2.1%2Br10...v6.2.1%2Br11)') $(count 'Second one') $(count 'Every change in this release (1)') $(count 'Third one')"

# --- the first release: no earlier tag, so the opening paragraph alone -------------------------------------------------
R="$WORK/first"; repo first
head="$(commit first "feat: the first one (#1)")"
notes "$R" v6.2.0 "$head"
check "a first release has the opening paragraph alone: one line, no section, no folded block" "0 1 0 0" \
	"$rc $(wc -l < "$WORK/out" | tr -d ' ') $(count '## ') $(count '<details>')"

# --- every section, in the order of the standard, each heading followed by a blank line ----------------------------------
R="$WORK/sections"; repo sections
commit sections "chore: start" > /dev/null; git -C "$R" tag v6.2.0
commit sections "feat: a new option (#21)" > /dev/null
commit sections "fix: a wrong result (#22)" > /dev/null
commit sections "build(images): take the new image (#23)" > /dev/null
commit sections "refactor!: drop the old flag (#24)" > /dev/null
commit sections "docs: explain it (#25)" > /dev/null
commit sections "ci: check it (#26)" > /dev/null
commit sections "test: cover it (#27)" > /dev/null
commit sections "chore(deps): bump it (#28)" > /dev/null
head="$(commit sections "perf: faster (#29)")"
notes "$R" v6.2.1 "$head"
check "the sections that have content come in the order of the standard" \
	"$(printf '%s\n' '## ⚠️ Breaking changes' '## ✨ New' '## 🐛 Fixed' '## 📦 Packaging')" "$(grep '^## ' "$WORK/out")"
check "each heading is followed by a blank line" "0" "$(awk '/^## /{getline n; if (n != "") bad++} END{print bad+0}' "$WORK/out")"
check "the folded block counts the nine commits, groups them by type, and compares the two tags" \
	"$(printf '%s\n' '**Features (1)**' '**Fixes (1)**' '**Documentation (1)**' '**Refactors (1)**' '**Tests (1)**' '**CI (1)**' '**Dependencies (2)**' '**Performance (1)**')" \
	"$(grep '^\*\*' "$WORK/out")"
check "the summary says nine and the compare link names both tags" "1 1" "$(count 'Every change in this release (9)') $(count 'compare/v6.2.0...v6.2.1)')"

# --- a subject with HTML is text --------------------------------------------------------------------------------------
R="$WORK/html"; repo html
commit html "chore: start" > /dev/null; git -C "$R" tag v6.2.0
head="$(commit html 'fix: handle <script>alert(1)</script> input (#31)')"
notes "$R" v6.2.1 "$head"
check "a subject with HTML reaches the notes as entities, never as tags" "0 2" "$(count '<script>') $(count '&lt;script&gt;')"

# --- a subject with a mention does not mention anybody ----------------------------------------------------------------
R="$WORK/mention"; repo mention
commit mention "chore: start" > /dev/null; git -C "$R" tag v6.2.0
head="$(commit mention 'fix: thank @someone for the report (#32)')"
notes "$R" v6.2.1 "$head"
check "a mention is written as an entity: no @ reaches the notes" "0 2" "$(count '@') $(count '&#64;someone')"

# --- backticks: an unpaired one is written as an entity, a pair stays code ----------------------------------------------
R="$WORK/backtick"; repo backtick
commit backtick "chore: start" > /dev/null; git -C "$R" tag v6.2.0
commit backtick 'fix: keep `one tick (#33)' > /dev/null
head="$(commit backtick 'fix: keep `code` (#34)')"
notes "$R" v6.2.1 "$head"
check "an unpaired backtick is an entity and a pair is kept as code" "2 2" "$(count '&#96;one tick') $(count '`code`')"

# --- a subject with a command in it is only text -----------------------------------------------------------------------
R="$WORK/command"; repo command
commit command "chore: start" > /dev/null; git -C "$R" tag v6.2.0
head="$(commit command 'fix: run $(touch x) now (#35)')"
notes "$R" v6.2.1 "$head"
check "a command in a subject is printed and not run: no file is made" "2 0" \
	"$(count '$(touch x)') $([ -e "$R/x" ] && echo 1 || echo 0)"

# --- more than six entries: the section keeps six, the folded block keeps all ------------------------------------------
R="$WORK/many"; repo many
commit many "chore: start" > /dev/null; git -C "$R" tag v6.2.0
for n in 1 2 3 4 5 6 7; do commit many "fix: item $n (#4$n)" > /dev/null; done
head="$(git -C "$R" rev-parse HEAD)"
notes "$R" v6.2.1 "$head"
check "a section keeps six lines and the folded block keeps all seven" "6 1" \
	"$(awk '/^## |^<details>/{s=$0} /^- Item /{c[s]++} END{print c["## 🐛 Fixed"]+0}' "$WORK/out") $(count '**Fixes (7)**')"

# --- a commit without a pull request is listed with its short hash and no link ------------------------------------------
R="$WORK/nopr"; repo nopr
commit nopr "chore: start" > /dev/null; git -C "$R" tag v6.2.0
commit nopr "chore: tidy the scripts" > /dev/null
head="$(git -C "$R" rev-parse HEAD)"
notes "$R" v6.2.1 "$head"
check "a commit without a pull request has its short hash and no link" "1" \
	"$(grep -c -E '^- Tidy the scripts \([0-9a-f]{7,}\)$' "$WORK/out")"

# --- an invalid tag, a missing variable and a git failure end with 1, an error line and no file -----------------------
for bad in v6.2 'v6.2.0+r2; touch x'; do
	notes "$R" "$bad" "$head"
	check "the tag '$bad' is refused: 1, no file, one error line" "1 none 1" "$rc $(size) $(err 'the tag')"
done

rm -f "$WORK/out"
(cd "$R" && env -i PATH="$PATH" HOME="$WORK" LC_ALL=C.UTF-8 TAG=v6.2.1 SHA="$head" NETAVARK=v2.1.0 AARDVARK=v2.1.0 \
	bash "$SCRIPT" "$WORK/out" 2> "$WORK/err")
rc=$?
check "a missing variable is refused, the error line names it" "1 none 1" "$rc $(size) $(err 'PODMAN is not set')"

notes "$R" v6.2.1 "$head" PODMAN=
check "a variable that is empty is refused, the error line names it" "1 none 1" "$rc $(size) $(err 'PODMAN is')"

notes "$R" v6.2.1 "$head" SHA=abc
check "a commit that is not a full id is refused, the error line says so" "1 none 1" "$rc $(size) $(err "the commit 'abc' is not a full commit id")"

notes "$R" v6.2.1 "$head" PODMAN='v6.2.1;touch x'
check "a version that is not a version is refused, the error line names it" "1 none 1" "$rc $(size) $(err "PODMAN is 'v6.2.1;touch x', not a version")"

(cd "$R" && env -i PATH="$PATH" HOME="$WORK" LC_ALL=C.UTF-8 TAG=v6.2.1 SHA="$head" NETAVARK=v2.1.0 AARDVARK=v2.1.0 \
	bash "$SCRIPT" > /dev/null 2> "$WORK/err")
rc=$?
check "without a file name it is a usage error: 2, and the usage line" "2 1" "$rc $(grep -c '^usage: TAG=' "$WORK/err")"

notes "$R" v6.2.1 0123456789abcdef0123456789abcdef01234567
check "a commit git cannot find is refused: 1, no file, the error line says so" "1 none 1" "$rc $(size) $(err 'the commit 0123456789abcdef0123456789abcdef01234567 is not in this repository')"

# --- the refusals of the git calls: each one fails with its own message, not with another one's ---------------------
R="$WORK/sections"; head="$(git -C "$R" rev-parse HEAD)"
notes "$R" v6.2.1 "$head" PATH="$WORK/fake:$PATH" FAKE_GIT=tags
check "the tags cannot be listed: refused, no file" "1 none 1" "$rc $(size) $(err 'the tags cannot be listed')"
notes "$R" v6.2.1 "$head" PATH="$WORK/fake:$PATH" FAKE_GIT=ancestor
check "a tag cannot be compared with the commit: refused, no file" "1 none 1" "$rc $(size) $(err 'v6.2.0 cannot be compared with')"
notes "$R" v6.2.1 "$head" PATH="$WORK/fake:$PATH" FAKE_GIT=subjects
check "the subjects cannot be read: refused, no file" "1 none 1" "$rc $(size) $(err 'the commits from v6.2.0 to')"
notes "$R" v6.2.1 "$head" PATH="$WORK/fake:$PATH" FAKE_GIT=hashes
check "the hashes cannot be read: refused, no file, and not the mismatch" "1 none 1 0" "$rc $(size) $(err 'the commits from v6.2.0 to') $(err 'the subjects and the hashes')"
notes "$R" v6.2.1 "$head" PATH="$WORK/fake:$PATH" FAKE_GIT=extra
check "the subjects and the hashes do not agree in number: refused, no file" "1 none 1" "$rc $(size) $(err 'the subjects and the hashes of v6.2.0')"

# --- a tag that is not a version is not a previous release -----------------------------------------------------------
R="$WORK/nonversion"; repo nonversion
commit nonversion "chore: start" > /dev/null; git -C "$R" tag v6.2.0
commit nonversion "chore: candidate" > /dev/null; git -C "$R" tag v6.2.1-rc1
commit nonversion "fix: last one (#2)" > /dev/null
notes "$R" v6.2.1 "$(git -C "$R" rev-parse HEAD)"
check "a tag that is not a version is left out of the previous releases" "0 1" "$rc $(count 'compare/v6.2.0...v6.2.1)')"

# --- a run that fails leaves no file of an earlier run ---------------------------------------------------------------
R="$WORK/sections"; head="$(git -C "$R" rev-parse HEAD)"
notes "$R" v6.2.1 "$head"
notes "$R" v6.2.1 0123456789abcdef0123456789abcdef01234567
check "a run that fails leaves no file of an earlier run" "none" "$(size)"

# --- release.yml: the notes are written before the reference is created, and gh release create reads that file -----
problems="$(python3 - "$HERE/.github/workflows/release.yml" <<'PY' 2>&1 || echo "the workflow could not be read"
import re, sys
import yaml

steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["publish"]["steps"]
runs = [s.get("run", "") or "" for s in steps]

def find(pattern):
    hits = [i for i, run in enumerate(runs) if re.search(pattern, run)]
    return hits[0] if hits else -1

notes = find(r"scripts/release/release-notes\.sh")
create = find(r"gh release create")
problems = []
if notes < 0 or create < 0 or "git/refs" not in runs[create]:
    problems.append("a step that writes the notes or creates the release is missing")
else:
    if not notes < create:
        problems.append("the notes are not written before the reference is created")
    if "--notes-file" not in runs[create] or re.search(r"--notes(?!-file)", runs[create]):
        problems.append("gh release create does not take --notes-file")
    written = re.search(r'release-notes\.sh "([^"]+)"', runs[notes])
    given = re.search(r'--notes-file "([^"]+)"', runs[create])
    if not written or not given or written.group(1) != given.group(1):
        problems.append("the file the notes are written to is not the one gh release create reads")
print("; ".join(problems))
PY
)"
check "the notes are written before the reference is created, and gh release create takes them with --notes-file" "" "$problems"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
