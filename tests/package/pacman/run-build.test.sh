#!/usr/bin/env bash
#
# Tests for the host side of scripts/package/pacman/run-build.sh with podman and the tag check
# stubbed: a version without its revision (6.2.0, the first release of a Podman version, whose tag
# has no revision) reaches the container as 6.2.0+r1; a revisioned version (6.2.0+r12) is passed
# unchanged; a revision of 0 is refused before podman is called. The script is copied into a
# temporary tree so that its root (and the package-version.sh it calls) is the copy's.
set -u

HERE="$(cd "$(dirname "$0")/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0

ok() { echo "ok   - $1"; pass=$((pass + 1)); }
no() { echo "FAIL - $1"; fail=$((fail + 1)); }

# A copy of the tree with the files the host side calls, and a verifier that always passes.
T="$WORK/tree"
mkdir -p "$T/scripts/package/pacman" "$T/scripts/package/images/arch" "$T/scripts/upstream" "$WORK/bin"
cp "$HERE/scripts/package/pacman/run-build.sh" "$T/scripts/package/pacman/"
cp "$HERE/scripts/package/package-version.sh" "$T/scripts/package/"
cp "$HERE/scripts/package/pacman/image-digest.sh" "$T/scripts/package/pacman/"
cp "$HERE/scripts/package/images/arch/Dockerfile" "$T/scripts/package/images/arch/"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/scripts/upstream/verify-tag.sh"

# A podman source with the tag v6.2.0, as the host side reads its commit date.
SRC="$WORK/podman-src"
git init -q "$SRC"
git -C "$SRC" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m release
git -C "$SRC" tag -a -m release v6.2.0
NET="$WORK/netavark-src"; AARD="$WORK/aardvark-src"
mkdir -p "$NET" "$AARD"

# podman stub: records every call; pull prints an id, inspect prints a date label, the rest succeed.
LOG="$WORK/podman.log"
cat > "$WORK/bin/podman" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$LOG"
case "\$1" in
	pull) echo sha256:0000 ;;
	image) echo 20260101.0 ;;
esac
exit 0
STUB
chmod +x "$WORK/bin/podman"

# run_case <version> : runs the host side, leaves the exit status in RC and the calls in LOG.
run_case() {
	rm -f "$LOG"
	RC=0
	PATH="$WORK/bin:$PATH" bash "$T/scripts/package/pacman/run-build.sh" "$SRC" "$NET" "$AARD" "$1" "$WORK/out" \
		> "$WORK/stdout" 2> "$WORK/stderr" || RC=$?
}

# 6.2.0 reaches the container as 6.2.0+r1.
run_case 6.2.0
if [ "$RC" -eq 0 ] && grep -q '^run ' "$LOG" && grep -qE 'run-build\.sh +6\.2\.0\+r1$' "$LOG"; then
	ok "6.2.0 reaches the container as 6.2.0+r1"
else
	no "6.2.0 reaches the container as 6.2.0+r1 (rc $RC)"; cat "$WORK/stderr"; cat "$LOG" 2>/dev/null
fi

# the base image is pulled by the digest the Dockerfile pins, read through image-digest.sh.
pin="$(bash "$HERE/scripts/package/pacman/image-digest.sh")"
if [ -n "$pin" ] && grep -qF "pull -q docker.io/library/archlinux@$pin" "$LOG" 2>/dev/null; then
	ok "the base image is pulled by the digest the Dockerfile pins"
else
	no "the base image is pulled by the digest the Dockerfile pins"; cat "$LOG" 2>/dev/null
fi

# 6.2.0+r12 is passed unchanged.
run_case 6.2.0+r12
if [ "$RC" -eq 0 ] && grep -qE 'run-build\.sh +6\.2\.0\+r12$' "$LOG"; then
	ok "6.2.0+r12 reaches the container unchanged"
else
	no "6.2.0+r12 reaches the container unchanged (rc $RC)"; cat "$WORK/stderr"; cat "$LOG" 2>/dev/null
fi

# 6.2.0+r0 is refused, and podman is never called.
run_case 6.2.0+r0
if [ "$RC" -ne 0 ] && [ ! -e "$LOG" ] && grep -q 'a revision starts at 1' "$WORK/stderr"; then
	ok "6.2.0+r0 is refused before podman is called"
else
	no "6.2.0+r0 is refused before podman is called (rc $RC)"; cat "$WORK/stderr"; cat "$LOG" 2>/dev/null
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
