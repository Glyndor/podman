#!/usr/bin/env bash
#
# Tests for scripts/package/pacman/build-pacman.sh against a fake payload: the .PKGINFO of both
# packages is exactly the one declared, the members are the ones the channel admits and no more, no
# .INSTALL is shipped, two packings of the same payload are byte-equal, and a version that is not
# X.Y.Z+rR, a payload under /etc/containers, /usr/share/containers or /usr/libexec, and a payload
# without netavark are refused. The packer needs bsdtar, which the workflow installs from
# libarchive-tools before the suites run; without it the suite fails at once and names the package.
# PACKER overrides the script under test (used to show that each test fails when its rule is removed).
set -u

HERE="$(cd "$(dirname "$0")/../../.." && pwd)"

if ! command -v bsdtar > /dev/null 2>&1; then
	echo "bsdtar is missing: install the libarchive-tools package" >&2
	exit 1
fi

SCRIPT="${PACKER:-$HERE/scripts/package/pacman/build-pacman.sh}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0
export SOURCE_DATE_EPOCH=1767225600

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else
		fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"
		# a packer that should succeed explains itself: its first lines of stderr
		if [ "$2" = 0 ] && [ -s "$WORK/err" ]; then head -n 5 "$WORK/err" | sed 's/^/      /'; fi
	fi
}

put() { mkdir -p "$(dirname "$1")"; printf 'aaaa\n' > "$1"; }

# A payload shaped like scripts/package/build-payload.sh's output for the arch family, with 5-byte files.
make_payload() { # <dir>
	local p="$1"
	rm -rf "$p"; mkdir -p "$p/main" "$p/sh" "$p/docker"
	put "$p/main/usr/bin/podman"; chmod 0755 "$p/main/usr/bin/podman"
	put "$p/main/usr/bin/podman-remote"
	put "$p/main/usr/lib/podman/netavark"
	put "$p/main/usr/lib/podman/aardvark-dns"
	put "$p/main/usr/lib/podman/rootlessport"
	put "$p/main/usr/share/man/man1/podman.1.gz"
	put "$p/sh/usr/bin/podmansh"
	mkdir -p "$p/docker/usr/bin" "$p/docker/usr/share/man/man1"
	ln -s podman "$p/docker/usr/bin/docker"
	put "$p/docker/usr/share/man/man1/docker.1.gz"
	printf 'NETAVARK_VERSION=2.1.0\nAARDVARK_VERSION=2.1.0\nCOMMON_VERSION=0.70.0\n' > "$p/facts.env"
}

# run_packer <payload> <version> <out> : the packer's status, its stderr in $WORK/err
run_packer() { bash "$SCRIPT" "$1" "$2" "$3" > /dev/null 2> "$WORK/err"; }

# members <package file> : the member list of a package, in archive order
members() { zstd -dc "$1" | bsdtar -tf -; }

# mtree_owners <package file> : "<entries> <entries not uid=0 gid=0>" of its .MTREE, the /set lines applied
mtree_owners() {
	zstd -dc "$1" | bsdtar -xOf - .MTREE | gzip -dc | awk '
		/^\/set/ { for (i = 2; i <= NF; i++) { if ($i ~ /^uid=/) su = substr($i, 5); if ($i ~ /^gid=/) sg = substr($i, 5) }; next }
		/^\.\// { u = su; g = sg; for (i = 2; i <= NF; i++) { if ($i ~ /^uid=/) u = substr($i, 5); if ($i ~ /^gid=/) g = substr($i, 5) }; n++; if (u != "0" || g != "0") bad++ }
		END { print n + 0, bad + 0 }'
}

PAYLOAD="$WORK/payload"
make_payload "$PAYLOAD"
OUT="$WORK/out"
run_packer "$PAYLOAD" 6.2.1+r8 "$OUT"; status=$?
check "the fake payload packs" 0 "$status"
PODMAN="$OUT/podman-6.2.1+r8-1-x86_64.pkg.tar.zst"
DOCKER="$OUT/podman-docker-6.2.1+r8-1-any.pkg.tar.zst"

# --- ownership: the packer runs as any user, so every .MTREE entry must say uid=0 gid=0 ---------
for p in "$PODMAN" "$DOCKER"; do
	read -r entries bad <<< "$(mtree_owners "$p")"
	check "$(basename "$p") has .MTREE entries" 1 "$([ "$entries" -gt 0 ] && echo 1 || echo 0)"
	check "every .MTREE entry of $(basename "$p") is uid=0 gid=0" 0 "$bad"
done

# --- .PKGINFO ---------------------------------------------------------------------------------
cat > "$WORK/podman.pkginfo.want" <<'EOF'
# Generated for the Glyndor release of podman 6.2.1+r8.
pkgname = podman
pkgbase = podman
xdata = pkgtype=pkg
pkgver = 6.2.1+r8-1
pkgdesc = Podman with its network stack, built from the upstream releases
url = https://podman.io
builddate = 1767225600
packager = Glyndor <noreply@glyndor.net>
size = 35
arch = x86_64
license = Apache-2.0 AND BSD-2-Clause AND BSD-3-Clause AND ISC AND MIT AND MPL-2.0
replaces = netavark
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
depend = shadow
EOF
cat > "$WORK/docker.pkginfo.want" <<'EOF'
# Generated for the Glyndor release of podman 6.2.1+r8.
pkgname = podman-docker
pkgbase = podman-docker
xdata = pkgtype=pkg
pkgver = 6.2.1+r8-1
pkgdesc = Emulate the Docker CLI using Podman
url = https://podman.io
builddate = 1767225600
packager = Glyndor <noreply@glyndor.net>
size = 5
arch = any
license = Apache-2.0 AND BSD-2-Clause AND BSD-3-Clause AND ISC AND MIT AND MPL-2.0
depend = podman=6.2.1+r8-1
provides = docker
conflict = docker
EOF
zstd -dc "$PODMAN" | bsdtar -xOf - .PKGINFO > "$WORK/podman.pkginfo.got"
zstd -dc "$DOCKER" | bsdtar -xOf - .PKGINFO > "$WORK/docker.pkginfo.got"
cmp -s "$WORK/podman.pkginfo.want" "$WORK/podman.pkginfo.got"; check "the podman .PKGINFO is exactly the declared one" 0 "$?"
cmp -s "$WORK/docker.pkginfo.want" "$WORK/docker.pkginfo.got"; check "the podman-docker .PKGINFO is exactly the declared one" 0 "$?"

# --- members ----------------------------------------------------------------------------------
members "$PODMAN" > "$WORK/podman.members"
members "$DOCKER" > "$WORK/docker.members"
cat > "$WORK/podman.members.want" <<'EOF'
.PKGINFO
.MTREE
usr/
usr/bin/
usr/bin/podman
usr/bin/podman-remote
usr/bin/podmansh
usr/lib/
usr/lib/podman/
usr/lib/podman/aardvark-dns
usr/lib/podman/netavark
usr/lib/podman/rootlessport
usr/share/
usr/share/man/
usr/share/man/man1/
usr/share/man/man1/podman.1.gz
EOF
cat > "$WORK/docker.members.want" <<'EOF'
.PKGINFO
.MTREE
usr/
usr/bin/
usr/bin/docker
usr/share/
usr/share/man/
usr/share/man/man1/
usr/share/man/man1/docker.1.gz
EOF
cmp -s "$WORK/podman.members.want" "$WORK/podman.members"; check "the podman member list is the declared one" 0 "$?"
cmp -s "$WORK/docker.members.want" "$WORK/docker.members"; check "the podman-docker member list is the declared one" 0 "$?"
grep -q '^\.INSTALL$' "$WORK/podman.members" "$WORK/docker.members"; check "no .INSTALL is shipped" 1 "$?"

# A file outside the allowed list is refused, and so is a file the channel does not admit under usr/share.
make_payload "$WORK/extra"; put "$WORK/extra/main/usr/share/foo/bar"
run_packer "$WORK/extra" 6.2.1+r8 "$WORK/extra-out"; check "a file outside the allowed paths is refused" 1 "$?"
# The podman-remote completions are admitted by their exact names, and a neighbour of them is refused.
make_payload "$WORK/remote"; put "$WORK/remote/main/usr/share/bash-completion/completions/podman-remote"
put "$WORK/remote/main/usr/share/zsh/site-functions/_podman-remote"
put "$WORK/remote/main/usr/share/fish/vendor_completions.d/podman-remote.fish"
run_packer "$WORK/remote" 6.2.1+r8 "$WORK/remote-out"; check "the podman-remote completions are admitted by their exact names" 0 "$?"
make_payload "$WORK/neighbour"; put "$WORK/neighbour/main/usr/share/zsh/site-functions/_podman-other"
run_packer "$WORK/neighbour" 6.2.1+r8 "$WORK/neighbour-out"; check "a neighbour of the podman-remote completions is refused" 1 "$?"
# quadlet.5 is admitted by its exact name in podman; the user-tmpfiles conf in podman-docker.
make_payload "$WORK/quadlet"; put "$WORK/quadlet/main/usr/share/man/man5/quadlet.5"
run_packer "$WORK/quadlet" 6.2.1+r8 "$WORK/quadlet-out"; check "quadlet.5 is admitted by its exact name" 0 "$?"
make_payload "$WORK/usertmp"; put "$WORK/usertmp/docker/usr/share/user-tmpfiles.d/podman-docker.conf"
run_packer "$WORK/usertmp" 6.2.1+r8 "$WORK/usertmp-out"; check "the podman-docker user-tmpfiles conf is admitted by its exact name" 0 "$?"
zstd -dc "$WORK/usertmp-out/podman-docker-6.2.1+r8-1-any.pkg.tar.zst" | bsdtar -tf - | grep -qx 'usr/share/user-tmpfiles.d/podman-docker.conf'
check "the podman-docker user-tmpfiles conf is a member of its package" 0 "$?"
# The profile.d scripts never reach the podman-docker package; any other profile.d file is refused.
make_payload "$WORK/profiled"; put "$WORK/profiled/docker/etc/profile.d/podman-docker.sh"
put "$WORK/profiled/docker/etc/profile.d/podman-docker.csh"
run_packer "$WORK/profiled" 6.2.1+r8 "$WORK/profiled-out"; check "a payload with the two profile.d scripts packs" 0 "$?"
zstd -dc "$WORK/profiled-out/podman-docker-6.2.1+r8-1-any.pkg.tar.zst" | bsdtar -tf - | grep -q '^etc/'
check "the podman-docker package has no etc/ member from the profile.d scripts" 1 "$?"
make_payload "$WORK/otherprofile"; put "$WORK/otherprofile/docker/etc/profile.d/other.sh"
run_packer "$WORK/otherprofile" 6.2.1+r8 "$WORK/otherprofile-out"; check "another etc/profile.d file is refused" 1 "$?"
make_payload "$WORK/profilepodman"; put "$WORK/profilepodman/main/etc/profile.d/podman-docker.sh"
run_packer "$WORK/profilepodman" 6.2.1+r8 "$WORK/profilepodman-out"; check "etc/profile.d/podman-docker.sh inside podman is refused" 1 "$?"
make_payload "$WORK/man5"; put "$WORK/man5/main/usr/share/man/man5/other.5"
run_packer "$WORK/man5" 6.2.1+r8 "$WORK/man5-out"; check "usr/share/man/man5/other.5 is refused" 1 "$?"
# Empty directories are not shipped.
make_payload "$WORK/emptydir"; mkdir -p "$WORK/emptydir/main/etc/empty"
run_packer "$WORK/emptydir" 6.2.1+r8 "$WORK/emptydir-out"; check "an empty directory in the payload packs" 0 "$?"
zstd -dc "$WORK/emptydir-out/podman-6.2.1+r8-1-x86_64.pkg.tar.zst" | bsdtar -tf - | grep -q '^etc'
check "an empty directory of the payload is not shipped" 1 "$?"
make_payload "$WORK/install"; put "$WORK/install/main/.INSTALL"
run_packer "$WORK/install" 6.2.1+r8 "$WORK/install-out"; check "a payload that holds an .INSTALL is refused (also covered by default deny in check_tree)" 1 "$?"

# --- reproducibility --------------------------------------------------------------------------
run_packer "$PAYLOAD" 6.2.1+r8 "$WORK/again"; sleep 1; run_packer "$PAYLOAD" 6.2.1+r8 "$WORK/again"
cmp -s "$PODMAN" "$WORK/again/podman-6.2.1+r8-1-x86_64.pkg.tar.zst"; check "two packings of the podman payload are byte-equal" 0 "$?"
cmp -s "$DOCKER" "$WORK/again/podman-docker-6.2.1+r8-1-any.pkg.tar.zst"; check "two packings of the podman-docker payload are byte-equal" 0 "$?"

# --- refusals ---------------------------------------------------------------------------------
for v in 6.2.1-1 6.2.1+8 v6.2.1+r8 6.2.1+rx 6.2.1+r0; do
	run_packer "$PAYLOAD" "$v" "$WORK/badver"; check "the version $v is refused" 1 "$?"
done
# A bare X.Y.Z (a first release tag) is normalised to +r1 by package-version.sh, so it is built as +r1.
run_packer "$PAYLOAD" 6.2.1 "$WORK/bare"; check "a bare version is built as +r1" 0 "$?"
[ -f "$WORK/bare/podman-6.2.1+r1-1-x86_64.pkg.tar.zst" ]; check "the bare version yields the +r1 package name" 0 "$?"

for root in etc/containers usr/share/containers usr/libexec; do
	make_payload "$WORK/root"; put "$WORK/root/main/$root/x"
	run_packer "$WORK/root" 6.2.1+r8 "$WORK/root-out"; status=$?
	check "a payload with a file under $root is refused" 1 "$status"
	case "$root" in
	usr/libexec) want='nothing installs under libexec' ;;
	*) want='containers-common owns it' ;;
	esac
	grep -q "$want" "$WORK/err"; check "the refusal for $root gives its reason" 0 "$?"
done

make_payload "$WORK/nonetavark"; rm "$WORK/nonetavark/main/usr/lib/podman/netavark"
run_packer "$WORK/nonetavark" 6.2.1+r8 "$WORK/nonetavark-out"; check "a payload without netavark is refused" 1 "$?"
# A link whose target climbs above the package root is refused for that reason.
make_payload "$WORK/escape"; rm "$WORK/escape/docker/usr/bin/docker"; ln -s ../../../../escape "$WORK/escape/docker/usr/bin/docker"
run_packer "$WORK/escape" 6.2.1+r8 "$WORK/escape-out"; check "a link that leaves the package root is refused" 1 "$?"
grep -q 'leaves the package root' "$WORK/err"; check "the refusal for a link that leaves the package root gives its reason" 0 "$?"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
