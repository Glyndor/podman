#!/usr/bin/env bash
#
# Prints the digest (sha256:...) of the Arch Linux base image that scripts/package/images/arch pins
# in its FROM line. The single place that reads the pin: run-build.sh and the workflows call it.
#
# Usage: image-digest.sh

set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
digest="$(sed -n 's|^FROM .*@\(sha256:[0-9a-f]\{64\}\)\( AS [A-Za-z0-9_.-]\{1,\}\)\{0,1\}$|\1|p' "$root/scripts/package/images/arch/Dockerfile")"
[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "no single pinned digest in the Dockerfile FROM line" >&2; exit 1; }
echo "$digest"
