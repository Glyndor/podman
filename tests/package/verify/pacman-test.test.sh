#!/usr/bin/env bash
#
# Tests of scripts/package/verify/pacman-test.sh without root and without a container: the argument contract, and
# each check of the script run on a condition that holds and on one that is broken, so a check that would pass
# without its condition shows up here. The functions are the script's own, extracted from it as the rpm test does,
# and pacman is a stub. The real run, as root on an Arch image, is the one in the log of the release.

set -u

HERE="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT="$HERE/scripts/package/verify/pacman-test.sh"
ENGINE="$HERE/scripts/package/verify/engine-files.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pass=0
fail=0
expect() { # <desc> <want> <got>: the outcome a case expects
	local desc="$1" want="$2" got="$3"
	if [ "$want" = "$got" ]; then
		echo "ok    $desc"
		pass=$((pass + 1))
	else
		echo "FAIL  $desc (want '$want', got '$got')"
		fail=$((fail + 1))
	fi
}

# The argument contract: a version that is not X.Y.Z+rR is refused before anything runs.
bash "$SCRIPT" "$WORK" "6.2.1" 6.2.1 img@sha256:0 > /dev/null 2>&1
expect "a version without the revision is refused" 2 "$?"
bash "$SCRIPT" "$WORK" "6.2.1+r8" > /dev/null 2>&1
expect "a missing image is refused" 1 "$?"
bash "$SCRIPT" "$WORK/none" "6.2.1+r8" 6.2.1 img@sha256:0 > /dev/null 2>&1
expect "a package folder that does not exist is refused" 1 "$?"

# Stubs: pacman answers with what the variables say, as the real one does for these calls.
STUB_VER="" STUB_QQ="" STUB_QKK="" STUB_QKK_RC=0 STUB_QL="" STUB_QO=""
pacman() {
	# shellcheck disable=SC2086 # the names are split on purpose
	case "$1" in
	-Q) echo "$2 $STUB_VER" ;;
	-Qq) printf '%s\n' $STUB_QQ ;;
	-Qkk) printf '%s\n' "$STUB_QKK"; return "$STUB_QKK_RC" ;;
	-Ql) printf '%s\n' "$STUB_QL" ;;
	-Qo) [ -n "$STUB_QO" ] && printf '%s\n' "$STUB_QO" ;;
	*) return 0 ;;
	esac
}
# setcap and the two tools of shadow, as the proof sees them: the stubs record what they are asked.
setcap() { echo "$*" >> "$WORK/setcap.log"; return "${STUB_SETCAP_RC:-0}"; }
getcap() { printf '%s\n' "$STUB_GETCAP"; }
newuidmap() { :; }
newgidmap() { :; }

# The functions of the script, as they are written there.
for f in packages same_version absent_arch altered shortnames_owner restore_caps enabled_units same_packages own_conf_stays check note clean_image names_gateway hosts_clean runtime_checks; do
	awk -v f="$f" 'index($0, f "() {") == 1 { if ($0 ~ /}$/) { print; next } p = 1 } p { print } p && $0 == "}" { p = 0 }' "$SCRIPT"
done > "$WORK/functions.sh"
want="6.2.1+r8-1"
own_conf="$WORK/50-glyndor-test.conf"
# The man directory and the pacman.conf that the altered check reads, as the image has them: no man directory,
# and a NoExtract that drops the man pages.
man_dir="$WORK/usr/share/man"
pacman_conf="$WORK/pacman.conf"
echo 'NoExtract = usr/share/man/* usr/share/info/*' > "$pacman_conf"
# shellcheck source=/dev/null # the functions written above
. "$WORK/functions.sh"

# same_version: the package that is installed is this release, not Arch's.
STUB_VER="6.2.1+r8-1"
same_version podman
expect "same_version passes on the release" 0 "$?"
STUB_VER="6.2.1-1"
same_version podman > /dev/null
expect "same_version fails on Arch's version" 1 "$?"

# absent_arch: the netavark of Arch is not installed.
STUB_QQ="podman netavark crun"
absent_arch > /dev/null
expect "absent_arch fails while Arch's netavark is installed" 1 "$?"
STUB_QQ="podman crun"
absent_arch
expect "absent_arch passes without Arch's network stack" 0 "$?"
STUB_QQ="podman aardvark-dns"
absent_arch > /dev/null
expect "absent_arch fails while Arch's aardvark-dns is installed" 1 "$?"

# altered: pacman -Qkk finds no changed file.
STUB_QKK="podman: 1200 total files, 0 altered files"
STUB_QKK_RC=0
altered podman
expect "altered passes with no altered file" 0 "$?"
STUB_QKK="warning: podman: /usr/bin/podman (Modification time mismatch)
podman: 1200 total files, 1 altered file"
STUB_QKK_RC=1
altered podman > /dev/null
expect "altered fails with an altered file" 1 "$?"

# altered: the one flagged entry that NoExtract causes is the man directory, in the warning form pacman prints, and
# only while the image drops it. Each case states all of its pacman output, so none depends on an earlier case.
man_warning="warning: podman: $man_dir (No such file or directory)"
man_summary="podman: 307 total files, 1 altered file"
STUB_QKK="$man_warning
$man_summary"
STUB_QKK_RC=1
STUB_QL="podman $man_dir/"
rm -f "$pacman_conf.nomans"
altered podman
expect "altered passes with the man directory NoExtract drops" 0 "$?"
mkdir -p "$man_dir"
altered podman > /dev/null 2>&1
expect "altered fails when the man directory exists" 1 "$?"
rmdir "$man_dir"
STUB_QL="podman /usr/bin/podman"
altered podman > /dev/null 2>&1
expect "altered fails when pacman does not list the man directory" 1 "$?"
STUB_QL="podman $man_dir/"
STUB_QKK="podman: 307 total files, 1 altered file"
altered podman > /dev/null 2>&1
expect "altered fails with a summary of an altered file and no warning" 1 "$?"
STUB_QKK="$man_warning
podman: 307 total files, 0 altered files"
altered podman > /dev/null 2>&1
expect "altered fails when the summary counts no altered file next to the man warning" 1 "$?"
STUB_QKK="warning: podman: /usr/bin/podman (Modification time mismatch)
$man_warning
podman: 307 total files, 2 altered files"
altered podman > /dev/null 2>&1
expect "altered fails with a named file changed next to the man directory" 1 "$?"
STUB_QKK="warning: podman: /usr/bin/podman (Modification time mismatch)
podman: 307 total files, 1 altered file"
altered podman > /dev/null 2>&1
expect "altered fails with a named file changed and no man directory" 1 "$?"
STUB_QKK="$man_warning
$man_summary"
sed -i 's/usr\/share\/man\/\*/usr\/share\/doc\/*/' "$pacman_conf"
altered podman > /dev/null 2>&1
expect "altered fails when the image does not drop the man pages" 1 "$?"
echo 'NoExtract = usr/share/man/* usr/share/info/*' > "$pacman_conf"
STUB_QKK=""
altered podman > /dev/null 2>&1
expect "altered fails when the package has no summary line" 1 "$?"
STUB_QKK="podman: 307 total files, 0 altered files"
STUB_QL=""
altered podman
expect "altered passes with no altered file even without the man directory" 0 "$?"

# shortnames_owner: the file is the one that Arch's containers-common ships.
STUB_QO="/usr/share/containers/registries.conf.d/00-shortnames.conf is owned by containers-common 1-1"
shortnames_owner /usr/share/containers/registries.conf.d/00-shortnames.conf
expect "shortnames_owner passes with the file of containers-common" 0 "$?"
STUB_QO="/usr/share/containers/registries.conf.d/00-shortnames.conf is owned by podman 6.2.1-1"
shortnames_owner /usr/share/containers/registries.conf.d/00-shortnames.conf > /dev/null
expect "shortnames_owner fails with the file of another package" 1 "$?"
STUB_QO=""
shortnames_owner /usr/share/containers/registries.conf.d/000-shortnames.conf > /dev/null 2>&1
expect "shortnames_owner fails with a file that nothing owns" 1 "$?"

# restore_caps: the two tools of shadow get the capability they need when they have neither setuid nor one.
rm -f "$WORK/setcap.log"
STUB_GETCAP="" STUB_SETCAP_RC=0
restore_caps > /dev/null
expect "restore_caps gives the capabilities when there are none" 0 "$?"
expect "restore_caps sets cap_setuid on newuidmap and cap_setgid on newgidmap" \
	"cap_setuid+ep newuidmap
cap_setgid+ep newgidmap" "$(cat "$WORK/setcap.log")"
STUB_GETCAP=""
STUB_SETCAP_RC=1
restore_caps > /dev/null 2>&1
expect "restore_caps fails when setcap fails" 1 "$?"
STUB_GETCAP="cap_setuid=ep cap_setgid=ep"
STUB_SETCAP_RC=1
restore_caps > /dev/null 2>&1
expect "restore_caps passes without setcap when the tools have their capabilities" 0 "$?"

# enabled_units: no unit of the package is enabled.
units="$WORK/systemd"
mkdir -p "$units/multi-user.target.wants"
[ -z "$(enabled_units "$units")" ] && r=0 || r=1
expect "no unit enabled passes with none linked" 0 "$r"
ln -s /usr/lib/systemd/system/podman.socket "$units/multi-user.target.wants/podman.socket"
[ -z "$(enabled_units "$units")" ] && r=0 || r=1
expect "no unit enabled fails with a podman unit linked" 1 "$r"

# same_packages: the packages after a removal are the ones before the install.
STUB_QQ="bash coreutils"
packages > "$WORK/base"
same_packages "$WORK/base"
expect "same_packages passes when the set is the same" 0 "$?"
STUB_QQ="bash coreutils netavark"
same_packages "$WORK/base" > /dev/null
expect "same_packages fails with a package left over" 1 "$?"

# own_conf_stays: the file the administrator wrote is still there, with its content.
rm -f "$own_conf"
own_conf_stays > /dev/null 2>&1 && r=0 || r=1
expect "own_conf_stays fails when the file is removed" 1 "$r"
echo '# written by the administrator before the update' > "$own_conf"
own_conf_stays
expect "own_conf_stays passes when the file is there" 0 "$?"

# ships_engine and ships_config: every file of the lists is on disk under the root.
GLYNDOR_ROOT="$WORK/root"
# shellcheck source=../../../scripts/package/verify/engine-files.sh
. "$ENGINE"
mkdir -p "$GLYNDOR_ROOT"
ships_engine > /dev/null 2>&1
expect "ships_engine fails with nothing on disk" 1 "$?"
ships_config > /dev/null 2>&1
expect "ships_config fails with nothing on disk" 1 "$?"
for f in "${ENGINE_FILES[@]}" "${CONFIG_FILES[@]}"; do
	mkdir -p "$GLYNDOR_ROOT$(dirname "$f")"
	echo x > "$GLYNDOR_ROOT$f"
done
ships_engine
expect "ships_engine passes with every engine file" 0 "$?"
ships_config
expect "ships_config passes with every configuration file" 0 "$?"
rm -f "$GLYNDOR_ROOT/usr/bin/podman"
ships_engine > /dev/null 2>&1
expect "ships_engine fails with one engine file missing" 1 "$?"

# check: a failed check is named, and the run goes on.
failed=()
check "a check that fails" false > "$WORK/check1"
check "a check that passes" true > "$WORK/check2"
grep -q '^FAIL  a check that fails$' "$WORK/check1"
expect "check names the failed check" 0 "$?"
grep -q '^ok    a check that passes$' "$WORK/check2"
expect "check goes on after a failed one" 0 "$?"
expect "check records the failed name" "a check that fails" "${failed[*]}"

# clean_image: the proof starts with no container package installed, because pacman would ask what to remove. The
# failing pacman runs in a subshell, so the stub above is still there for the cases after it.
STUB_QQ="bash coreutils util-linux"
clean_image > /dev/null 2>&1
expect "clean_image passes on the packages of the clean stage" 0 "$?"
STUB_QQ="bash coreutils containers-common netavark"
clean_image > /dev/null 2>&1
expect "clean_image fails with containers-common and netavark installed" 1 "$?"
STUB_QQ="bash podman-docker"
clean_image > /dev/null 2>&1
expect "clean_image fails with podman-docker installed" 1 "$?"
( pacman() { return 1; }; clean_image ) > /dev/null 2>&1
expect "clean_image fails when pacman cannot list the packages" 1 "$?"

# runtime_checks: the runtime checks are sourced after the checks of the install, and the pass fails when the sourced
# file does not run to its end, so that silence is not a pass. runtime_cleanup is the file's own; it is recorded here.
runtime_cleanup() { echo cleaned >> "$WORK/cleanup.log"; }
here="$WORK/stand"
mkdir -p "$here"
failed=()
rm -f "$WORK/cleanup.log"
printf 'runtime_checks_ran=1\n' > "$here/runtime-checks.sh"
runtime_checks > /dev/null
expect "runtime_checks passes when the sourced file runs to its end" "" "${failed[*]}"
expect "runtime_checks cleans up after the file ran" "cleaned" "$(cat "$WORK/cleanup.log")"
failed=()
rm -f "$WORK/cleanup.log"
printf 'echo sourced\n' > "$here/runtime-checks.sh"
runtime_checks > /dev/null 2>&1
expect "runtime_checks names the file that did not run to its end" "the runtime checks ran to their end" "${failed[*]}"
expect "runtime_checks does not clean up when the file did not run" "" "$(cat "$WORK/cleanup.log" 2> /dev/null)"

# hosts_clean: a container started without --no-hosts takes the hosts file of the runner's podman, which names
# host.containers.internal at the gateway of the runner, so the probes of the proofs would go to the runner.
printf '127.0.0.1\tlocalhost\n169.254.1.2\thost.containers.internal host.docker.internal\n' > "$WORK/hosts-gateway"
printf '127.0.0.1\tlocalhost\n' > "$WORK/hosts-clean"
hosts_clean "$WORK/hosts-gateway" > /dev/null 2>&1
expect "a hosts file that names host.containers.internal is refused" 1 "$?"
hosts_clean "$WORK/hosts-clean" > /dev/null 2>&1
expect "a hosts file without host.containers.internal is accepted" 0 "$?"

# runtime-checks.sh sourced before check exists: its guard exits before any check or command of the file runs.
RC="$HERE/scripts/package/verify/runtime-checks.sh"
bash -c '. "$1"' _ "$RC" > /dev/null 2> "$WORK/early.err"
expect "sourcing runtime-checks.sh before check is defined is refused" 1 "$?"
grep -q 'check is not defined yet' "$WORK/early.err"
expect "the refusal names the missing check" 0 "$?"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
