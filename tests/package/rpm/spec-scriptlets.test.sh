#!/usr/bin/env bash
#
# The %pretrans and %posttrans of podman.spec, which keep what an administrator wrote in /etc/containers when the packages
# that own it are replaced. They are cut out of the spec and run here on a copy of /etc/containers, with an rpm that
# answers what the real one answers for the cases (owned or not, changed or not, %ghost or not) and with NO find on the
# PATH, since the minimal images of Amazon Linux, Leap and Tumbleweed have none: a scriptlet that needed it saved
# nothing there, without a word, and the update lost registries.conf and policy.json (podman#97, Leap 16.1).
set -u
umask 022
unset ZYPP_IS_RUNNING

HERE="$(cd "$(dirname "$0")/../../.." && pwd)"
SPEC="$HERE/scripts/package/rpm/podman.spec"
WORK="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"; fi
}

# The scriptlets as rpm hands them to sh: %% is a % after the macros are expanded, and the directory is this one's.
cut_scriptlet() { # <name>: the body between %<name> -p /bin/sh and its exit 0
	sed -n "/^%$1 -p \\/bin\\/sh\$/,/^exit 0\$/p" "$SPEC" | sed '1d' | sed 's/%%/%/g' | sed "s#/etc/containers#$WORK/etc/containers#g; s#/var/lib/glyndor/#$WORK/var/lib/glyndor/#g"
}
cut_scriptlet pretrans > "$WORK/pretrans.sh"
cut_scriptlet posttrans > "$WORK/posttrans.sh"
check "the pretrans is found in the spec" 1 "$([ "$(wc -l < "$WORK/pretrans.sh")" -gt 5 ] && echo 1 || echo 0)"
check "the posttrans is found in the spec" 1 "$([ "$(wc -l < "$WORK/posttrans.sh")" -gt 5 ] && echo 1 || echo 0)"
check "neither of them runs find" 0 "$(grep -v '^[[:space:]]*#' "$WORK/pretrans.sh" "$WORK/posttrans.sh" | grep -c '\bfind\b')"

# An rpm that says what the cases need: OWNED are the files a package owns, MODIFIED those rpm -V reports with the digest flag,
# GHOST those it marks %ghost, LINKED those it reports with the link flag, one name per line; the vendor of podman is VENDOR. As the real one, -qf --qf and -Vf answer
# for every file of the package, not only the one asked about.
mkdir -p "$WORK/bin" "$WORK/tools"
cat > "$WORK/bin/rpm" <<'RPM'
#!/bin/sh
has() { printf '%s\n' "$1" | grep -qxF -e "$2"; }
case "$1" in
	-q) [ "$2" = --qf ] && printf '%s\n' "${VENDOR:-SUSE LLC}"; exit 0 ;;
	-qf)
		if [ "$2" != --qf ]; then has "$OWNED" "$2"; exit; fi
		has "$OWNED" "$4" || exit 1
		printf '%s\n' "$OWNED" | while IFS= read -r o; do
			flags=cn; has "$GHOST" "$o" && flags=cng
			case "$3" in '[%{FILENAMES}'*) printf '%s %s\n' "$o" "$flags" ;; *) printf '%s:%s\n' "$flags" "$o" ;; esac
		done ;;
	-Vf)
		has "$OWNED" "$2" || exit 1
		printf '%s\n' "$MODIFIED" | while IFS= read -r m; do [ -n "$m" ] && printf 'S.5....T.  c %s\n' "$m"; done
		printf '%s\n' "$LINKED" | while IFS= read -r m; do [ -n "$m" ] && printf '....L....  c %s\n' "$m"; done
		exit 0 ;;
esac
RPM
chmod +x "$WORK/bin/rpm"
# The plain tools the scriptlets use and no find: the PATH is these and the rpm above, nothing else.
for t in sh grep cp mv rm mkdir cat ln stat id mktemp rmdir; do ln -sf "$(command -v "$t")" "$WORK/tools/$t"; done
check "the PATH of the test has no find" 1 "$(PATH="$WORK/tools:$WORK/bin" command -v find > /dev/null 2>&1; echo $?)"

E="$WORK/etc/containers"
S="$WORK/var/lib/glyndor/podman"
O="$WORK/outside"
M="$WORK/mock" # a command put here for one case answers instead of the plain one
fresh() { rm -rf "${WORK:?}/etc" "${WORK:?}/var" "${O:?}" "${M:?}"; mkdir -p "$E/registries.conf.d" "$E/certs.d/host" "$WORK/var/lib" "$O" "$M"
	OWNED=""; MODIFIED=""; GHOST=""; LINKED=""; VENDOR=""
	for f in registries.conf policy.json storage.conf containers.conf registries.conf.d/50-admin.conf certs.d/host/ca.crt; do echo "changed $f" > "$E/$f"; done; }
runs() { PATH="$M:$WORK/tools:$WORK/bin" OWNED="$OWNED" MODIFIED="$MODIFIED" GHOST="$GHOST" LINKED="$LINKED" VENDOR="${VENDOR:-SUSE LLC}" sh "$WORK/$1.sh" > "$WORK/out.$1" 2>&1; }
# The same, from a parent of its own: another transaction. The exit keeps that shell from becoming the scriptlet.
other() { PATH="$M:$WORK/tools:$WORK/bin" OWNED="$OWNED" MODIFIED="$MODIFIED" GHOST="$GHOST" LINKED="$LINKED" VENDOR="${VENDOR:-SUSE LLC}" sh -c 'sh "$0"; exit $?' "$WORK/$1.sh" > "$WORK/out.$1" 2>&1; }
mock() { # <command> <body>: the body runs in its place; "$real" is the plain command
	printf '#!/bin/sh\nreal=%s\n%s\n' "$WORK/tools/$1" "$2" > "$M/$1"; chmod +x "$M/$1"; }
# The one snapshot there is, pending or already used.
snap() { local x; for x in "$S"/pending.* "$S"/saved.*/config; do [ -d "$x" ] && { printf '%s' "$x"; return; }; done; printf '%s' "$S/none"; }
names() { local n; for n in "$@"; do printf '%s\n' "$E/$n"; done; } # <name>...: one path per line
saved() { (cd "$(snap)" 2> /dev/null && find . -type f -o -type l | sed 's#^\./##' | LC_ALL=C sort | paste -sd' '); }
read_or() { cat "$1" 2> /dev/null || echo absent; }
listing() { (cd "$O" && find . -mindepth 1 | LC_ALL=C sort | paste -sd' '); }

fresh
OWNED="$(names registries.conf policy.json storage.conf registries.conf.d/50-admin.conf certs.d/host/ca.crt)"
MODIFIED="$(names registries.conf policy.json registries.conf.d/50-admin.conf certs.d/host/ca.crt)"
GHOST="$(names storage.conf)"
runs pretrans
check "the pretrans sets aside what a package owns and rpm reports changed, at every level, and what it marks %ghost" \
	"certs.d/host/ca.crt policy.json registries.conf registries.conf.d/50-admin.conf storage.conf" "$(saved)"
check "and it sets aside nothing that no package owns (containers.conf is the administrator's own)" 0 "$([ -e "$(snap)/containers.conf" ] && echo 1 || echo 0)"
check "and the files themselves are still there, untouched" "changed policy.json" "$(cat "$E/policy.json")"
check "and the copies are readable by root alone" 700 "$(stat -c %a "$(snap)" 2> /dev/null)"
check "and the directories above them, which other things share, stay readable" "755 755" "$(stat -c %a "${S%/*}" "$S" 2> /dev/null | paste -sd' ')"
fresh; OWNED="$(names policy.json registries.conf)"; MODIFIED="$(names policy.json)"; runs pretrans
check "a file that a package owns and that is unchanged is not set aside" "policy.json" "$(saved)"
fresh; OWNED="$(names policy.json registries.conf)"; MODIFIED="$OWNED"; VENDOR=Glyndor; runs pretrans
check "when the installed podman is already Glyndor's nothing is set aside: what is there belongs to the administrator" "" "$(saved)"

# The posttrans: what the update removed is put back, what it left is not overwritten.
fresh; OWNED="$(names registries.conf policy.json storage.conf certs.d/host/ca.crt)"; MODIFIED="$OWNED"; runs pretrans
rm -rf "$E/registries.conf" "$E/policy.json" "$E/certs.d"; echo "written by the package" > "$E/storage.conf"
runs posttrans
check "the posttrans puts back registries.conf" "changed registries.conf" "$(read_or "$E/registries.conf")"
check "and policy.json" "changed policy.json" "$(read_or "$E/policy.json")"
check "and a file in a subdirectory, which the update removed with it" "changed certs.d/host/ca.crt" "$(read_or "$E/certs.d/host/ca.crt")"
check "and leaves alone a file the update put there" "written by the package" "$(cat "$E/storage.conf")"
check "and says which files it kept" 3 "$(grep -c 'podman: kept your' "$WORK/out.posttrans")"
check "and the copies stay, under a name no posttrans reads again" "certs.d/host/ca.crt policy.json registries.conf storage.conf|0" \
	"$(saved)|$(find "$S" -maxdepth 1 -name 'pending.*' | wc -l)"
check "and no temporary entry is left in the configuration" 0 "$(find "$E" -name '.glyndor.*' | wc -l)"
rm "$E/policy.json"; runs posttrans
check "and a second posttrans puts nothing back" absent "$(read_or "$E/policy.json")"

# What may already be on the disk. A destination that exists is not written, through a link or otherwise.
fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; echo ORIGINAL > "$O/other"; ln -s "$O/other" "$E/policy.json.glyndor-saved"
runs pretrans
check "a link where a copy used to be written is not written through" ORIGINAL "$(cat "$O/other")"
fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; echo ORIGINAL > "$E/policy.json.glyndor-saved"
runs pretrans
check "a file that was already there is not overwritten" ORIGINAL "$(read_or "$E/policy.json.glyndor-saved")"

# A linked directory is not entered.
fresh; mkdir "$O/d"; echo key > "$O/d/ca.key"; ln -s "$O/d" "$E/certs.d/linked"; ln -s "$O/d" "$E/linked"
OWNED="$(names certs.d/linked/ca.key linked/ca.key)"; MODIFIED="$OWNED"; runs pretrans
check "nothing is written or copied behind a linked directory" "./d ./d/ca.key|" "$(listing)|$(saved)"
check "and it says so" 2 "$(grep -c 'is a link, nothing under it' "$WORK/out.pretrans")"
fresh; mv "$E" "$O/containers"; ln -s "$O/containers" "$E"; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; runs pretrans
check "nor when /etc/containers itself is a link, and it says so" "|0|1" \
	"$(saved)|$([ -e "$O/containers/policy.json.glyndor-saved" ] && echo 1 || echo 0)|$(grep -c 'is a link, nothing under it' "$WORK/out.pretrans")"
fresh; mkdir "$O/d"; echo planted > "$O/d/ca.key.glyndor-saved"; ln -s "$O/d" "$E/certs.d/linked"
runs posttrans
check "the posttrans changes nothing behind a linked directory" "./d ./d/ca.key.glyndor-saved" "$(listing)"
fresh; OWNED="$(names certs.d/host/ca.crt)"; MODIFIED="$OWNED"; runs pretrans
rm -rf "$E/certs.d/host"; ln -s "$O" "$E/certs.d/host"; runs posttrans
check "a directory that became a link receives nothing, the copy stays and it says where" "|certs.d/host/ca.crt|1" \
	"$(listing)|$(saved)|$(grep -c 'could not put back .*; your copy is' "$WORK/out.posttrans")"
fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; runs pretrans
rm "$E/policy.json"; ln -s "$O/missing" "$E/policy.json"; runs posttrans
check "a link that points nowhere is something there: it is left as it is" "1 " "$([ -L "$E/policy.json" ] && echo 1 || echo 0) $(listing)"
fresh; mv "$E/policy.json" "$O/real"; ln -s "$O/real" "$E/policy.json"; OWNED="$(names policy.json)"; GHOST="$OWNED"; runs pretrans
rm "$E/policy.json"; runs posttrans
check "a file that was a link comes back as the same link" "$O/real" "$(readlink "$E/policy.json" || echo none)"

fresh; echo inner > "$O/t"; ln -s "$O/t" "$E/lnk"; OWNED="$(names lnk)"; GHOST="$OWNED"; runs pretrans
rm "$E/lnk" "$O/t"; mkdir "$E/lnk" "$O/t"; echo outside > "$O/t/secret"; runs posttrans
check "a saved link that now leads to a directory is not walked into" absent "$(read_or "$E/lnk/secret")"

# Only what the pretrans of this transaction recorded is put back.
fresh; rm "$E/policy.json"; echo planted > "$E/policy.json.glyndor-saved"
runs pretrans; runs posttrans
check "a file is not put back for having a suffix" absent "$(read_or "$E/policy.json")"
fresh; rm "$E/policy.json"; mkdir -p "$S/saved-config"; echo STALE > "$S/saved-config/policy.json"
runs posttrans
check "without a pretrans, what is already in the state directory is not put back" "absent|STALE" "$(read_or "$E/policy.json")|$(read_or "$S/saved-config/policy.json")"
fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; other pretrans # that transaction stops here
rm "$E/policy.json"; runs posttrans
check "what an interrupted transaction left is not put back by one without a pretrans" absent "$(read_or "$E/policy.json")"
check "and it is kept for the administrator" "changed policy.json" "$(read_or "$(snap)/policy.json")"
fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; other pretrans
mock mv 'exit 1'; VENDOR=Glyndor; runs pretrans; rm "$E/policy.json"; runs posttrans
check "nor by a later one that could not move it" absent "$(read_or "$E/policy.json")"
fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; runs pretrans
VENDOR=Glyndor; runs pretrans; rm "$E/policy.json"; runs posttrans
check "a second transaction of the same process does not use what the first one left" "absent|changed policy.json" \
	"$(read_or "$E/policy.json")|$(read_or "$(snap)/policy.json")"
fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; runs pretrans
mock mv 'exit 1'; VENDOR=Glyndor; runs pretrans
check "and the pretrans fails if it cannot move it away" 1 "$?"
fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"
ZYPP_IS_RUNNING=$$ other pretrans; rm "$E/policy.json"; ZYPP_IS_RUNNING=$$ other posttrans
check "under zypper, which runs the two from different parents, it comes back" "changed policy.json" "$(read_or "$E/policy.json")"
for value in 1 self/../1; do
	fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"
	ZYPP_IS_RUNNING=$value other pretrans; rm "$E/policy.json"; ZYPP_IS_RUNNING=$value other posttrans
	check "ZYPP_IS_RUNNING=$value, which is not the parent of the parent, binds nothing together" absent "$(read_or "$E/policy.json")"
done
fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; runs pretrans
mkdir "$O/state"; mv "$S"/* "$O/state/"; rmdir "$S"; ln -s "$O/state" "$S"; rm "$E/policy.json"; echo other > "$O/state/other"
before="$(cd "$O" && find . | LC_ALL=C sort)"; runs posttrans
check "a state directory that became a link is neither read nor emptied" "absent|same" \
	"$(read_or "$E/policy.json")|$([ "$before" = "$(cd "$O" && find . | LC_ALL=C sort)" ] && echo same || echo changed)"
for part in "${S%/*}" "$S"; do
	fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; mkdir -p "$part"; chmod 775 "$part"; runs pretrans
	check "the pretrans refuses a state path that its group can write (${part##*/})" "1|" "$?|$(saved)"
	fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; runs pretrans; chmod 757 "$part"; rm "$E/policy.json"; runs posttrans
	check "and the posttrans puts nothing back from one that others can write (${part##*/})" absent "$(read_or "$E/policy.json")"
	fresh; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; mkdir -p "$part"
	mock stat "case \"\$3\" in '$part') echo '12345 drwxr-xr-x' ;; *) exec \"\$real\" \"\$@\" ;; esac"; runs pretrans
	check "and one that belongs to someone else (${part##*/})" "1|" "$?|$(saved)"
done
fresh; mkdir -p "${S%/*}"; ln -s "$O" "$S"; OWNED="$(names policy.json)"; MODIFIED="$OWNED"; runs pretrans
check "a link at the state directory is refused and not written through" "1|" "$?|$(listing)"

# What cannot be set aside stops the replacement.
for t in mkdir cp; do
	fresh; OWNED="$(names policy.json)"; GHOST="$OWNED"; mock "$t" 'exit 1'; runs pretrans
	check "the pretrans fails when $t fails, and leaves the file" "1|changed policy.json" "$?|$(read_or "$E/policy.json")"
done
fresh; OWNED="$(names certs.d/host/ca.crt policy.json registries.conf)"; MODIFIED="$OWNED"
# shellcheck disable=SC2016
mock cp 'case "$2" in */policy.json) echo partial > "$3"; exit 1 ;; esac; exec "$real" "$@"'; runs pretrans
check "after one copy fails the others are still made, the partial one goes and the pretrans fails" "1|certs.d/host/ca.crt registries.conf" "$?|$(saved)"
fresh; VENDOR=""; mock mkdir 'exit 1'; mock cp 'exit 1'; runs pretrans
check "with nothing to set aside, nothing has to work: the pretrans passes" "0|0" "$?|$([ -e "$S" ] && echo 1 || echo 0)"

# What changes while a file is being put back.
restore_while() { # <name> <what cp does first>
	fresh; echo ORIGINAL > "$O/other"; OWNED="$(names "$1")"; MODIFIED="$OWNED"; runs pretrans; rm "$E/$1"
	mock cp "$2"; runs posttrans; }
restore_while policy.json "ln -s '$O/other' '$E/policy.json'; exec \"\$real\" \"\$@\""
check "a link that appears at the destination is not written through, and the copy stays" "ORIGINAL|changed policy.json" "$(cat "$O/other")|$(read_or "$(snap)/policy.json")"
restore_while policy.json "echo admin > '$E/policy.json'; exit 1"
check "a file that appears while the copy fails is neither replaced nor removed" admin "$(read_or "$E/policy.json")"
restore_while policy.json "echo admin > '$E/policy.json'; exec \"\$real\" \"\$@\""
check "nor one that appears while the copy succeeds" admin "$(read_or "$E/policy.json")"
check "and no temporary entry is left there" 0 "$(find "$E" -name '.glyndor.*' | wc -l)"
restore_while certs.d/host/ca.crt "\"$WORK/tools/mv\" '$E/certs.d/host' '$E/certs.d/aside'; ln -s '$O' '$E/certs.d/host'; exec \"\$real\" \"\$@\""
check "a directory replaced by a link during the copy receives nothing behind the link" "./other" "$(listing)"
fresh; OWNED="$(names certs.d/host/ca.crt)"; MODIFIED="$OWNED"; runs pretrans; rm "$E/certs.d/host/ca.crt"; chmod 775 "$E/certs.d/host"; runs posttrans
check "nothing is put into a directory that others can write" "absent|1" \
	"$(read_or "$E/certs.d/host/ca.crt")|$(grep -c 'could not put back' "$WORK/out.posttrans")"

# A changed link, which rpm -V reports with the link flag and no digest.
for kind in file missing directory; do
	fresh; echo target > "$O/file"; mkdir "$O/directory"; echo key > "$O/directory/inner"
	rm "$E/policy.json"; ln -s "$O/$kind" "$E/policy.json"; OWNED="$(names policy.json)"; LINKED="$OWNED"; runs pretrans
	kept_as="$(readlink "$(snap)/policy.json" || echo none)"
	rm "$E/policy.json"; runs posttrans
	check "a changed link ($kind target) is set aside as a link and comes back as it was" "$O/$kind|$O/$kind" \
		"$kept_as|$(readlink "$E/policy.json" || echo none)"
	check "and nothing in its target ($kind) is touched" "./directory ./directory/inner ./file" "$(listing)"
done
fresh; OWNED="$(names policy.json)"; LINKED="$OWNED"; runs pretrans
check "the link flag on what is not a link sets nothing aside" "" "$(saved)"

# Names are names, not patterns.
odd=('bad[.conf' 'a+b (1).conf' 'my file.conf' 'q?*^$.conf' 'back\slash.conf' 'certs.d/ho st/c{1}|.crt')
for kind in changed ghost; do
	fresh; mkdir -p "$E/certs.d/ho st"; for f in "${odd[@]}"; do echo "mine $f" > "$E/$f"; done
	OWNED="$(names "${odd[@]}")"
	if [ "$kind" = changed ]; then MODIFIED="$OWNED"; else GHOST="$OWNED"; fi
	runs pretrans; for f in "${odd[@]}"; do rm "$E/$f"; done; runs posttrans
	got=0; for f in "${odd[@]}"; do [ "$(read_or "$E/$f")" = "mine $f" ] && got=$((got + 1)); done
	check "a $kind file with spaces or pattern characters in its name comes back" "${#odd[@]}" "$got"
done
for kind in changed ghost; do
	fresh; for f in a.conf axconf x 'x g'; do echo mine > "$E/$f"; done
	OWNED="$(names a.conf axconf x 'x g')"
	if [ "$kind" = changed ]; then MODIFIED="$(names axconf 'x g')"; else GHOST="$(names axconf 'x g')"; fi
	runs pretrans
	check "a name is not matched by the line of another $kind file" "axconf x g" "$(saved)"
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
