#!/usr/bin/env bash
#
# Package the payload of scripts/package/build-payload.sh as Arch pacman packages: podman for
# x86_64, and the any-architecture podman-docker. Run inside the Arch build image, where bsdtar and
# zstd are; the packages are packed by hand, as the Glyndor podup packer does, so the same payload
# and the same SOURCE_DATE_EPOCH give the same bytes.
#
# The paths each package may install are the podman and podman-docker lines of the channel's
# scripts/admit/package-paths.txt, copied here: the channel is another repository. Anything else in
# the payload refuses the build, and so does a file under /etc/containers, /usr/share/containers or
# /usr/libexec: containers-common owns the first two on Arch, and nothing installs under libexec.
#
# Usage: build-pacman.sh <payload-dir> <version> <out-dir>
#   <version> is X.Y.Z or X.Y.Z+rR, normalised to +rR (see package-version.sh); SOURCE_DATE_EPOCH must be set to digits

set -euo pipefail

die() { echo "$*" >&2; exit 1; }

payload="$(cd "${1:?payload dir}" && pwd)"
# A first release has no revision in its tag (6.2.0 becomes 6.2.0+r1); 6.2.0+r0 is refused by package-version.sh.
version="$(bash "$(dirname "${BASH_SOURCE[0]}")/../package-version.sh" "${2:?version X.Y.Z or X.Y.Z+rR}")"
out="$(mkdir -p "${3:?output dir}" && cd "$3" && pwd)"
sde="${SOURCE_DATE_EPOCH:-}"

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+r[0-9]+$ ]] || die "bad version, expected X.Y.Z+rR: $version"
[[ "$sde" =~ ^[0-9]+$ ]] || die "SOURCE_DATE_EPOCH must be digits"
[ -f "$payload/facts.env" ] || die "no facts.env in $payload: the payload was not built"

# The versions the channel admits for netavark and aardvark-dns (products.txt): any other is a stop.
netavark_version=""
aardvark_version=""
while IFS='=' read -r key value; do
	case "$key" in
	NETAVARK_VERSION) netavark_version="$value" ;;
	AARDVARK_VERSION) aardvark_version="$value" ;;
	esac
done < "$payload/facts.env"
[ "$netavark_version" = 2.1.0 ] || die "netavark is '$netavark_version', the channel admits 2.1.0"
[ "$aardvark_version" = 2.1.0 ] || die "aardvark-dns is '$aardvark_version', the channel admits 2.1.0"

license="Apache-2.0 AND BSD-2-Clause AND BSD-3-Clause AND ISC AND MIT AND MPL-2.0"

# Patterns of package-paths.txt; a `>` pattern is a link target only, kept in its own array.
# The netavark units and man pages are named exactly: Arch's netavark ships them and this package replaces it.
# The podman-remote completions are named exactly too: the package ships usr/bin/podman-remote.
podman_paths=(usr/bin/podman usr/bin/podman-remote usr/bin/podmansh usr/lib/podman/
	'usr/lib/systemd/system/podman*.service' 'usr/lib/systemd/system/podman*.socket' 'usr/lib/systemd/system/podman*.timer'
	'usr/lib/systemd/user/podman*.service' 'usr/lib/systemd/user/podman*.socket' 'usr/lib/systemd/user/podman*.timer'
	usr/lib/systemd/system-generators/podman-system-generator usr/lib/systemd/user-generators/podman-user-generator
	usr/lib/systemd/system/netavark-dhcp-proxy.service usr/lib/systemd/system/netavark-dhcp-proxy.socket
	usr/lib/systemd/system/netavark-firewalld-reload.service usr/lib/systemd/system/netavark-nftables-reload.service
	usr/share/man/man1/netavark.1 usr/share/man/man7/netavark-firewalld.7 usr/share/man/man5/quadlet.5
	usr/lib/tmpfiles.d/podman.conf usr/share/user-tmpfiles.d/podman.conf usr/share/podman/
	usr/share/doc/podman/ usr/share/licenses/podman/ 'usr/share/man/man*/podman*.gz' 'usr/share/man/man*/podman*'
	usr/share/bash-completion/completions/podman usr/share/zsh/site-functions/_podman
	usr/share/fish/vendor_completions.d/podman.fish
	usr/share/bash-completion/completions/podman-remote usr/share/zsh/site-functions/_podman-remote
	usr/share/fish/vendor_completions.d/podman-remote.fish)
podman_links=()
docker_paths=(usr/bin/docker usr/lib/tmpfiles.d/podman-docker.conf usr/share/user-tmpfiles.d/podman-docker.conf 'usr/share/man/man*/docker*'
	usr/share/doc/podman-docker/ usr/share/licenses/podman-docker/)
docker_links=(usr/bin/podman 'usr/share/man/man*/podman*')

# matches <path> <d|f> <pattern>: a directory (d) matches when its components match the pattern's, a file (f)
# must be the pattern or, for a folder pattern (trailing /), be under it. Each component is matched with a shell glob.
matches() {
	local rel="$1" kind="$2" pat="$3" folder=0 p="$3" i n
	local -a pc xc
	if [[ "$pat" == */ ]]; then folder=1; p="${pat%/}"; fi
	IFS=/ read -r -a pc <<< "$p"
	IFS=/ read -r -a xc <<< "$rel"
	local np=${#pc[@]} nx=${#xc[@]}
	n=$((nx < np ? nx : np))
	for ((i = 0; i < n; i++)); do
		# shellcheck disable=SC2254
		case "${xc[i]}" in ${pc[i]}) ;; *) return 1 ;; esac
	done
	# The empty directories were deleted before the check, so a directory here leads to an entry that a
	# pattern admits; the components that match are all it needs.
	if [ "$kind" = d ]; then return 0; fi
	if [ "$folder" = 1 ]; then ((nx >= np)); else ((nx == np)); fi
}

# allowed <path> <d|f> <pattern>...
allowed() {
	local rel="$1" kind="$2" pat
	shift 2
	for pat in "$@"; do
		matches "$rel" "$kind" "$pat" && return 0
	done
	return 1 # no pattern of the list allows the path
}

# normalize <relative path>: collapses . and .. ; fails if the path leaves the package root
normalize() {
	local -a parts acc=()
	local p
	IFS=/ read -r -a parts <<< "$1"
	for p in "${parts[@]}"; do
		case "$p" in
		'' | .) ;;
		..)
			((${#acc[@]} > 0)) || return 1
			unset 'acc[-1]'
			;;
		*) acc+=("$p") ;;
		esac
	done
	local IFS=/
	echo "${acc[*]:-}"
}

# check_tree <stage>: every entry is a directory, a regular file or a link, allowed by allow/links
check_tree() {
	local stage="$1" p rel target resolved
	while IFS= read -r -d '' p; do
		rel="${p#"$stage"/}"
		if [ -L "$p" ]; then
			allowed "$rel" f "${allow[@]}" || die "$rel: a link the package may not install"
			target="$(readlink "$p")"
			[[ "$target" != /* ]] || die "$rel: absolute link $target"
			resolved="$(normalize "$(dirname "$rel")/$target")" || die "$rel: link $target leaves the package root"
			allowed "$resolved" f "${allow[@]}" "${links[@]}" || die "$rel: link target $resolved is not an allowed place"
		elif [ -d "$p" ]; then
			allowed "$rel" d "${allow[@]}" || die "$rel: a directory the package may not install"
		elif [ -f "$p" ]; then
			[ "$(stat -c %h "$p")" = 1 ] || die "$rel: a hard link"
			allowed "$rel" f "${allow[@]}" || die "$rel: a file the package may not install"
		else
			die "$rel: not a file, directory or link"
		fi
	done < <(find "$stage" -mindepth 1 -print0)
}

# pack <stage> <name> <arch> <description> <relations>: writes .PKGINFO, .MTREE and the package in out
pack() {
	local stage="$1" name="$2" arch="$3" desc="$4" relations="$5"
	local size file order="$work/$name.order"

	[ ! -e "$stage/.PKGINFO" ] && [ ! -e "$stage/.MTREE" ] && [ ! -e "$stage/.INSTALL" ] \
		|| die "$name: the payload holds .PKGINFO, .MTREE or .INSTALL"
	check_tree "$stage"
	size="$(find "$stage" -type f -printf '%s\n' | awk '{ s += $1 } END { print s + 0 }')"

	{
		printf '# Generated for the Glyndor release of podman %s.\n' "$version"
		printf 'pkgname = %s\npkgbase = %s\n' "$name" "$name"
		printf 'xdata = pkgtype=pkg\npkgver = %s-1\n' "$version"
		printf 'pkgdesc = %s\nurl = https://podman.io\nbuilddate = %s\n' "$desc" "$sde"
		printf 'packager = Glyndor <noreply@glyndor.net>\nsize = %s\narch = %s\n' "$size" "$arch"
		printf 'license = %s\n' "$license"
		printf '%s\n' "$relations"
	} > "$stage/.PKGINFO"

	find "$stage" -type d -exec chmod 0755 {} +
	find "$stage" -type f -exec sh -c '
		for f; do
			case "$(stat -c %A "$f")" in *x*) chmod 0755 "$f" ;; *) chmod 0644 "$f" ;; esac
		done' sh {} +
	find "$stage" -mindepth 1 -exec touch -h -d "@$sde" {} +

	# The member list: .PKGINFO first, then the rest sorted in the C locale. .MTREE describes all of it.
	(cd "$stage" && find . -mindepth 1 ! -path ./.PKGINFO -print0 | LC_ALL=C sort -z | sed -z 's|^\./||') > "$work/$name.members"
	{ printf '.PKGINFO\0'; cat "$work/$name.members"; } > "$work/$name.mtree-list"
	(cd "$stage" && bsdtar --create --file - --format=mtree \
		--options '!all,use-set,type,uid,gid,mode,time,size,sha256,link' \
		--uid 0 --gid 0 --uname root --gname root --no-recursion --null --files-from "$work/$name.mtree-list" | gzip -n -9) > "$stage/.MTREE"
	chmod 0644 "$stage/.MTREE"
	touch -h -d "@$sde" "$stage/.MTREE"

	{ printf '.PKGINFO\0.MTREE\0'; cat "$work/$name.members"; } > "$order"
	file="$out/$name-$version-1-$arch.pkg.tar.zst"
	(cd "$stage" && bsdtar --create --file - --format=gnutar --no-recursion --null --files-from "$order" \
		--uid 0 --gid 0 --uname root --gname root --numeric-owner | zstd --quiet -19 -T1) > "$file"
	chmod 0644 "$file"
	echo "$file"
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The podman package: the main and sh trees of the payload, with no configuration of its own.
podman_stage="$work/podman"
mkdir -p "$podman_stage"
cp -a "$payload/main/." "$podman_stage/"
cp -a "$payload/sh/." "$podman_stage/"
for required in usr/bin/podman usr/lib/podman/netavark usr/lib/podman/aardvark-dns; do
	[ -e "$podman_stage/$required" ] || die "the payload has no $required"
done
for root in etc/containers usr/share/containers usr/libexec; do
	[ ! -e "$podman_stage/$root" ] && [ ! -L "$podman_stage/$root" ] \
		|| die "the payload has $root: containers-common owns it on Arch, and nothing installs under libexec"
done
# Empty directories are not shipped: the packages hold files and links only.
find "$podman_stage" -mindepth 1 -type d -empty -delete

docker_stage="$work/podman-docker"
mkdir -p "$docker_stage"
cp -a "$payload/docker/." "$docker_stage/"
# The channel admits nothing that a login shell runs, so the profile.d scripts stay out of this package.
rm -f "$docker_stage/etc/profile.d/podman-docker.sh" "$docker_stage/etc/profile.d/podman-docker.csh"
find "$docker_stage" -mindepth 1 -type d -empty -delete

allow=("${podman_paths[@]}")
links=("${podman_links[@]}")
podman_relations='replaces = netavark
replaces = aardvark-dns
conflict = netavark
conflict = aardvark-dns
provides = netavark=2.1.0
provides = aardvark-dns=2.1.0
provides = container-network-stack=2
provides = podman-remote
depend = catatonit
depend = conmon>=1:2.1.7
depend = containers-common
depend = oci-runtime
depend = glibc
depend = libgcc
depend = libseccomp
depend = nftables
depend = passt>=2026_07_16
depend = shadow'
pack "$podman_stage" podman x86_64 "Podman with its network stack, built from the upstream releases" "$podman_relations"

allow=("${docker_paths[@]}")
links=("${docker_links[@]}")
docker_relations='depend = podman='"$version"'-1
provides = docker
conflict = docker'
pack "$docker_stage" podman-docker any "Emulate the Docker CLI using Podman" "$docker_relations"
