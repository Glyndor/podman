#!/usr/bin/env bash
#
# The whole build of the Arch pacman packages, from three upstream trees the release verified:
# on the host it verifies the tags, builds the Arch image pinned in scripts/package/images/arch
# with the snapshot of the archive that matches its day, and runs the build inside it, with 8 GB of
# memory. Inside the container (PDARCH_INSIDE=1) it builds the payload with build-payload.sh, takes
# the short-name list from containers-common, drops the configuration containers-common owns, and
# packs the two packages with build-pacman.sh.
#
# Usage: run-build.sh <podman-src> <netavark-src> <aardvark-src> <version> <out-dir>
#   <version> is X.Y.Z or X.Y.Z+rR (normalised to +rR, see package-version.sh); the tags are vX.Y.Z
#   for podman, netavark and aardvark-dns

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
image="localhost/pdarch-build:dev"

if [ "${PDARCH_INSIDE:-0}" = 1 ]; then
	# A fixed folder, not mktemp: cargo writes the source path into the binary (the OUT_DIR of
	# netavark_proxy.rs), and a random folder made netavark differ between two builds. The
	# container is new for each build, so the folder is empty.
	work=/build
	rm -rf "$work"
	mkdir "$work"
	trap 'rm -rf "$work"' EXIT
	# The sources are mounted read-only: make and cargo write into the tree, so build from a copy.
	mkdir "$work/src"
	cp -a /src/podman /src/netavark /src/aardvark "$work/src/"
	src="$work/src"
	# git refuses a tree owned by another user, and the sources come from the host.
	git config --global --add safe.directory '*'
	shortnames="$(grep -m1 '/00-shortnames\.conf$' < <(pacman -Qql containers-common) || true)"
	[ -s "$shortnames" ] || { echo "containers-common ships no 00-shortnames.conf" >&2; exit 1; }
	bash /scripts/package/build-payload.sh "$src/podman" "$src/netavark" "$src/aardvark" "$work/payload" arch "$shortnames" >&2
	# containers-common owns these on Arch: the packages do not carry them.
	for t in main sh docker; do
		rm -rf "$work/payload/$t/etc/containers" "$work/payload/$t/usr/share/containers"
	done
	bash /scripts/package/pacman/build-pacman.sh "$work/payload" "${2:?version}" /out
	exit 0
fi

podman_src="${1:?podman source}"
netavark_src="${2:?netavark source}"
aardvark_src="${3:?aardvark-dns source}"
# 6.2.0 (a first release, unrevisioned tag) becomes 6.2.0+r1; 6.2.0+r0 is refused here, before podman.
version="$(bash "$root/scripts/package/package-version.sh" "${4:?version X.Y.Z or X.Y.Z+rR}")"
out="$(mkdir -p "${5:?output dir}" && cd "$5" && pwd)"

[[ "$version" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\+r[0-9]+$ ]] || { echo "bad version, expected X.Y.Z+rR: $version" >&2; exit 1; }
release="${BASH_REMATCH[1]}"

for pair in "$podman_src:v$release" "$netavark_src:v2.1.0" "$aardvark_src:v2.1.0"; do
	bash "$root/scripts/upstream/verify-tag.sh" "${pair%%:*}" "${pair#*:}" >&2
done
# The source date is the commit of the tag: the packages are the same bytes for the same inputs.
epoch="$(git -C "$podman_src" log -1 --format=%ct "v$release")"
export SOURCE_DATE_EPOCH="$epoch"

# The snapshot of the archive is the day the pinned image was made (its version label).
pulled="$(podman pull -q "docker.io/library/archlinux@$(bash "$here/image-digest.sh")")"
stamp="$(podman image inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "$pulled")"
snapshot="$(echo "${stamp%%.*}" | sed -E 's|^([0-9]{4})([0-9]{2})([0-9]{2})$|\1/\2/\3|')"
[[ "$snapshot" =~ ^[0-9]{4}/[0-9]{2}/[0-9]{2}$ ]] || { echo "no snapshot date in the image label: $stamp" >&2; exit 1; }

podman build -q --build-arg "SNAPSHOT=$snapshot" -t "$image" "$root/scripts/package/images/arch" >&2

podman run --rm --name pdarch-build --memory 8g --cpus "${PDARCH_CPUS:-5}" \
	-e PDARCH_INSIDE=1 -e SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" \
	-v "$podman_src:/src/podman:ro" -v "$netavark_src:/src/netavark:ro" -v "$aardvark_src:/src/aardvark:ro" \
	-v "$root/scripts:/scripts:ro" -v "$out:/out" \
	"$image" bash "/scripts/package/pacman/run-build.sh" "" "$version"
