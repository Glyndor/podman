#!/usr/bin/env bash
#
# Prove the packages of this repository for Arch Linux on a clean Arch image, with pacman, before they are signed or
# published: a fresh install, then the install over Arch's own Podman, which is what a user gets from pacman -Syu, and
# after each one the removal, which must leave the system as it was. It starts containers with and without root, and
# containers find each other by name, the same proofs as the rpm packages. A package that installs and does not start
# is not published.
#
# Run as root inside a privileged container of the Arch image pinned in scripts/package/images/arch/Dockerfile, with the
# packages of one architecture in <pkg-dir>. The packages are put in a repository of their own on disk, which pacman
# reads above [core] as the channel of the packages does, so the package named podman is this release and not Arch's.
#
# Every check runs even when an earlier one failed, so one run says everything that is wrong; the exit status is 1
# when any failed. The checks are named in the log.
#
# Usage: pacman-test.sh <pkg-dir> <version X.Y.Z+rR> <podman X.Y.Z> <image>
#   <image> is the container image the started containers run, a reference by digest.

set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
scripts="$(cd "$here/../.." && pwd)"
pkgs="$(cd "${1:?package dir}" && pwd)"
version="${2:?version X.Y.Z+rR}"
podman_version="${3:?podman version}"
# shellcheck disable=SC2034 # read by runtime-checks.sh, which this script sources
image="${4:?image to run, by digest}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+r[0-9]+$ ]] || { echo "bad version, expected X.Y.Z+rR: $version" >&2; exit 2; }
want="$version-1"

# What this script runs on the machine has to be there before anything is installed on it.
bash "$scripts/package/require-tools.sh" pacman "$here/test-tools.txt" || exit 1
# The proof starts on a clean Arch: with a package of a container already installed, pacman asks what to remove
# and answers no, and nothing installs. The image of the workflow is the clean stage of the Dockerfile for this reason.
clean_image() {
	local names found
	names="$(pacman -Qq)" || return 1
	found="$(grep -E 'containers-common|netavark|aardvark|podman|crun' <<< "$names")" || true
	if [ -n "$found" ]; then echo "not a clean Arch, these packages are installed: $found" >&2; return 1; fi
}
clean_image || exit 1

ls "$pkgs"/podman-"$version"-1-*.pkg.tar.zst > /dev/null 2>&1 || { echo "no podman package of $version in $pkgs" >&2; exit 1; }
# The package of podman-docker is in the set when the build made it; it is proved beside podman then.
names=(podman)
docker=""
if ls "$pkgs"/podman-docker-"$version"-1-any.pkg.tar.zst > /dev/null 2>&1; then names=(podman-docker podman); docker=1; fi

# --- the machine ---------------------------------------------------------------------------------
# A CI container owns its cgroup but passes no controllers down to children, so the runtime fails with
# "controller pids is not available". Move this shell into a child cgroup and enable the controllers for the
# siblings, as the Docker-in-Docker entrypoint does.
if [ -w /sys/fs/cgroup/cgroup.subtree_control ]; then
	mkdir -p /sys/fs/cgroup/pacman-test-init
	echo $$ > /sys/fs/cgroup/pacman-test-init/cgroup.procs 2> /dev/null || true
	while read -r c; do
		echo "+$c" > /sys/fs/cgroup/cgroup.subtree_control 2> /dev/null || true
	done < /sys/fs/cgroup/cgroup.controllers
fi

# Arch puts the helpers of Podman under /usr/lib/podman, and its containers-common ships the shortnames file as 00-.
ENGINE_HELPERS=/usr/lib/podman
CONFIG_SHORTNAMES=00-shortnames.conf
# shellcheck source=engine-files.sh
. "$here/engine-files.sh"
failed=()
check() { # <name> <command...>: run it, say how it went, and go on
	local name="$1"
	shift
	echo "== $name"
	if "$@"; then echo "ok    $name"; else echo "FAIL  $name"; failed+=("$name"); fi
}
note() { echo "-- $*"; }

# The names of the packages installed, which is what a removal must return the machine to.
packages() { pacman -Qq | sort; }
base="$(mktemp)"
packages > "$base"

# --- the repository ------------------------------------------------------------------------------
# The packages are put in a repository in a directory of their own, indexed here, and read by pacman as a channel
# is, with the packages unsigned because the channel signs them, not this proof.
repo="$(mktemp -d)"
chmod 755 "$repo" # pacman downloads as its own user, which must read the repository
cp "$pkgs"/*.pkg.tar.zst "$repo/"
add_repo() {
	repo-add "$repo/glyndor-test.db.tar.gz" "$repo"/*.pkg.tar.zst > /dev/null || return 1
	local conf
	conf="$(mktemp)"
	awk -v r="$repo" '/^\[core\]/ && !done { print "[glyndor-test]"; print "SigLevel = Optional TrustAll"; print "Server = file://" r; print ""; done = 1 } { print }' /etc/pacman.conf > "$conf" \
		&& cat "$conf" > /etc/pacman.conf
	rm -f "$conf"
	pacman -Sy --noconfirm > /dev/null && pacman -Sl glyndor-test | awk -v w="$want" '$2 == "podman" && $3 == w { f = 1 } END { exit !f }'
}

# --- what the package says -----------------------------------------------------------------------
same_version() { [ "$(pacman -Q "$1" 2> /dev/null)" = "$1 $want" ]; }
absent_arch() { # the netavark and aardvark-dns of Arch are not installed
	local names
	names="$(pacman -Qq)" || return 1
	! grep -q -x -e netavark -e aardvark-dns <<< "$names"
}
pacman_conf=/etc/pacman.conf
man_dir=/usr/share/man
altered() { # <package...>: pacman -Qkk finds no file of them changed or missing, but the man directory NoExtract drops
	local out pkg warns man_n altered_n
	# The return code is not read: pacman -Qkk leaves it set when it finds an altered file, and the summary line of
	# each package is the evidence. A package without exactly one summary line fails the check.
	out="$(pacman -Qkk "$@" 2>&1)"
	[ "$(grep -c 'total files,' <<< "$out")" -eq "$#" ] || return 1
	for pkg in "$@"; do
		[ "$(grep -c -x -e "$pkg: [0-9]* total files, [0-9]* altered files\{0,1\}" <<< "$out")" -eq 1 ] || return 1
		altered_n="$(sed -n "s/^$pkg: [0-9]* total files, \([0-9]*\) altered files\{0,1\}\$/\1/p" <<< "$out")"
		warns="$(sed -n "s/^warning: $pkg: //p" <<< "$out")"
		man_n=0
		if [ -n "$warns" ]; then
			# The base image does not extract man pages (NoExtract in pacman.conf), so /usr/share/man is never created
			# and -Qkk counts it as one altered file. That warning is the only one accepted, and only as many times as
			# the summary counts altered files.
			man_n="$(grep -c -x -F "$man_dir (No such file or directory)" <<< "$warns")"
			[ "$man_n" -eq "$(wc -l <<< "$warns")" ] || return 1
		fi
		[ "$man_n" -le 1 ] && [ "$altered_n" = "$man_n" ] || return 1
		if [ "$man_n" -eq 1 ]; then
			grep -q -x -F "$pkg $man_dir/" <<< "$(pacman -Ql "$pkg")" || return 1
			[ ! -e "$man_dir" ] || return 1
			grep -q '^NoExtract.*usr/share/man/\*' "$pacman_conf" || return 1
		fi
	done
	return 0
}
shortnames_owner() { # <file>: the file is the one of Arch's containers-common, which ships it
	grep -q 'is owned by containers-common ' <<< "$(pacman -Qo "$1" 2> /dev/null)"
}
restore_caps() { # shadow's newuidmap and newgidmap carry neither the setuid bit nor a capability in this image, so
	# the proof gives them the capability the rpm proof restores, and says so in the log
	local tool path cap
	for tool in newuidmap newgidmap; do
		path="$(command -v "$tool")" || return 1
		[ -u "$path" ] && continue
		grep -q cap_set <<< "$(getcap "$path" 2> /dev/null)" && continue
		note "$tool has neither setuid nor capabilities in this image; giving it the capability"
		case "$tool" in newuidmap) cap=cap_setuid ;; *) cap=cap_setgid ;; esac
		setcap "$cap+ep" "$path" || return 1
	done
}
enabled_units() { find "$1" -type l -name 'podman*' 2> /dev/null; }
same_packages() { [ "$(packages)" = "$(cat "$1")" ]; }

# --- containers, as root and without root, once the package is the one installed -----------------
own_conf=/etc/containers/registries.conf.d/50-glyndor-test.conf
keep_own_conf() {
	mkdir -p /etc/containers/registries.conf.d \
		&& echo '# written by the administrator before the update' > "$own_conf"
}
own_conf_stays() { grep -q 'written by the administrator' "$own_conf" 2> /dev/null; }

package_checks() { # what a user can see of the install, the same after a fresh install and after the update over Arch
	local n
	for n in "${names[@]}"; do check "$n is the package of this release, $want" same_version "$n"; done
	check "the netavark and aardvark-dns of Arch are not installed, the ones of the package replace them" absent_arch
	check "pacman -Dk finds no broken dependency" pacman -Dk
	check "pacman -Qkk finds no altered file of the package" altered "${names[@]}"
	check "podman says the version that was built" bash "$scripts/verify/package-state.sh" version "$podman_version"
	check "no unit of the package is enabled" test -z "$(enabled_units /etc/systemd)"
	check "every engine file of the package is on disk" ships_engine
	check "every configuration file of the containers-common of the release is on disk" ships_config
	check "the shortnames file is the one of Arch's containers-common, which ships it" shortnames_owner "/usr/share/containers/registries.conf.d/$CONFIG_SHORTNAMES"
	check "newuidmap and newgidmap carry a setuid bit or a capability, which the rootless proofs need" restore_caps
	runtime_checks
}

# A container started without --no-hosts takes the hosts file of the podman that started it, which names
# host.containers.internal at the gateway of that podman: the probes of the proofs would then reach the runner and not
# this machine. The proofs need the file without the name.
names_gateway() { grep -qw host.containers.internal "${1:-/etc/hosts}"; }
hosts_clean() { ! names_gateway "$@"; }

# The runtime checks run when runtime-checks.sh is sourced, after the checks above, so the install they prove is
# the one of this pass. The file is sourced here and not at the top: before this point `check` does not exist.
# runtime_checks_ran is set by its last line; when it is not, the checks did not run and the pass fails.
runtime_checks() {
	check "the hosts file of this container does not name host.containers.internal: the run of the proof needs --no-hosts" hosts_clean
	runtime_checks_ran=""
	# shellcheck source=runtime-checks.sh
	. "$here/runtime-checks.sh"
	check "the runtime checks ran to their end" test "$runtime_checks_ran" = 1
	if [ "$runtime_checks_ran" = 1 ]; then runtime_cleanup; fi
}

remove_all() { # <baseline file>: the removal leaves the packages, the files and the administrator's configuration as they were
	podman --storage-driver vfs rm -af > /dev/null 2>&1 || true
	check "podman and what depends on it are removed" pacman -Rns --noconfirm "${names[@]}"
	check "no package is left that was not there before" same_packages "$1"
	check "nothing of the package is left in /usr/bin" test -z "$(ls /usr/bin/podman /usr/bin/podman-remote /usr/bin/docker 2> /dev/null)"
	check "nothing of the package is left in $ENGINE_HELPERS" test ! -e "$ENGINE_HELPERS/netavark"
	check "the configuration the administrator wrote stays" own_conf_stays
}

# --- scenario 1: a fresh install on the image as it is -------------------------------------------
fresh() {
	check "a file the administrator writes in /etc/containers is in place before the install" keep_own_conf
	check "the packages install from the repository on the image as it is" pacman -S --noconfirm "${names[@]}"
	package_checks
	remove_all "$base"
}

# --- scenario 2: the install over Arch's own Podman, which an update of the system takes ---------
over_arch() {
	local arch=(extra/podman extra/netavark extra/aardvark-dns)
	[ -z "$docker" ] || arch+=(extra/podman-docker)
	check "the Podman of Arch, netavark and aardvark-dns install from Arch's repositories" pacman -S --noconfirm "${arch[@]}"
	check "a file the administrator writes in /etc/containers is in place before the update" keep_own_conf
	check "pacman -Syu takes this release over Arch's packages" pacman -Syu --noconfirm
	package_checks
	check "the update leaves the administrator's configuration in place" own_conf_stays
	remove_all "$base"
}

check "the packages are put in a repository pacman reads" add_repo
fresh
over_arch

echo
if [ "${#failed[@]}" -gt 0 ]; then
	echo "pacman test failed on archlinux: ${failed[*]}"
	exit 1
fi
echo "pacman test passed on archlinux: podman $podman_version, $want"
