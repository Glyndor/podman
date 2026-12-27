#!/usr/bin/env bash
#
# Tests for how the Arch packages go from the build job of reusable-pacman.yml to the comparison in its test job:
#   - both downloads land directly in their comparison folder (merge-multiple, so no folder named after the artifact);
#   - the comparison step fails when a folder is empty, and passes when both folders hold the same packages.
# The step is read from the workflow and run for real, with RUNNER_TEMP pointing at scratch folders.
# shellcheck disable=SC2016 # the texts replaced in the workflow are literal expressions of Actions
set -u

HERE="$(cd "$(dirname "$0")/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0
WF="$HERE/.github/workflows/reusable-pacman.yml"

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"; fi
}

# violations [workflow file]: one line per way the download layout does not hold; a rule that cannot run prints "rule failed"
violations() {
	python3 -I - "${1:-$WF}" <<'PY' 2>&1 || echo "rule failed"
import sys, yaml

doc = yaml.safe_load(open(sys.argv[1]))
steps = doc["jobs"]["test"]["steps"]
downloads = [s for s in steps if str(s.get("uses", "")).startswith("actions/download-artifact@")]
want = {"${{ runner.temp }}/pkgs": "pkgs", "${{ runner.temp }}/rebuild": "rebuild"}
paths = {}
for s in downloads:
    w = s.get("with") or {}
    paths[str(w.get("path", ""))] = w
if sorted(paths) != sorted(want):
    print(f"the downloads land in {sorted(paths)}, expected {sorted(want)}")
for p, w in paths.items():
    if w.get("merge-multiple") is not True:
        print(f"the download into {p} does not set merge-multiple: true")
    if w.get("digest-mismatch") != "error":
        print(f"the download into {p} does not fail on a digest mismatch")
compare = [s for s in steps if "Check the second build" in str(s.get("name", ""))]
if len(compare) != 1:
    print("the comparison step is missing")
else:
    run = compare[0].get("run", "")
    for folder in ("pkgs", "rebuild"):
        if f'[ -f "$RUNNER_TEMP/{folder}/$f" ]' not in run:
            print(f"the comparison does not fail when {folder} misses a package")
PY
}

echo "the real workflow:"
check "the downloads land directly in their folders, merged, digest checked" "" "$(violations)"

echo "the workflows that break one rule each:"
broken="$WORK/no-merge.yml"
sed '/merge-multiple: true/d' "$WF" > "$broken"
got="$(violations "$broken")"
case "$got" in *"does not set merge-multiple"*) check "a download without merge-multiple is detected" "yes" "yes" ;;
	*) check "a download without merge-multiple is detected" "yes" "no: $got" ;; esac

broken="$WORK/no-check.yml"
sed '/missing from the rebuild/d' "$WF" > "$broken"
got="$(violations "$broken")"
case "$got" in *"does not fail when rebuild"*) check "a comparison without the missing-file check is detected" "yes" "yes" ;;
	*) check "a comparison without the missing-file check is detected" "yes" "no: $got" ;; esac

# the comparison step itself, run with bash from the repository root
step_run() { # <file>
	python3 -I - "$1" <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
print(next(s["run"] for s in doc["jobs"]["test"]["steps"] if "Check the second build" in str(s.get("name", ""))))
PY
}
step_run "$WF" > "$WORK/compare.sh"

run_compare() { # <pkgs folder> <rebuild folder>: prints the exit status and the output
	(cd "$HERE" && RUNNER_TEMP="$WORK/runner" VERSION=5.0.0+r1 timeout 60 bash "$WORK/compare.sh") > "$WORK/out" 2>&1
	echo "$?"
}

mkdir -p "$WORK/runner/pkgs" "$WORK/runner/rebuild"
rc="$(run_compare)"
check "an empty pair of folders fails the comparison" "1" "$rc"
check "the empty folder is named in the failure" "yes" "$(grep -q 'missing from the build: podman-5.0.0+r1-1-x86_64.pkg.tar.zst' "$WORK/out" && echo yes || echo no)"

for f in $(bash "$HERE/scripts/release/pacman/names.sh" release 5.0.0+r1); do
	printf 'same bytes\n' > "$WORK/runner/pkgs/$f"
	printf 'same bytes\n' > "$WORK/runner/rebuild/$f"
done
rc="$(run_compare)"
check "two folders with the same packages pass the comparison" "0" "$rc"

printf 'other bytes\n' > "$WORK/runner/rebuild/$(bash "$HERE/scripts/release/pacman/names.sh" release 5.0.0+r1 | head -n 1)"
rc="$(run_compare)"
check "a package that differs between the two builds fails the comparison" "1" "$rc"

# the image pin is read from the Dockerfile by the helper, never written in a workflow
literal="$(grep -rl 'archlinux@sha256' "$HERE/.github/workflows" || true)"
check "no workflow writes the image digest as a literal" "" "$literal"

# the proof's podman steps run as root (sudo) and read the pin through the helper
podman_calls="$(python3 -I - "$WF" <<'PY2'
import re, sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
steps = {s.get("name", ""): s.get("run", "") for s in doc["jobs"]["test"]["steps"]}
build = steps.get("Build the Arch Linux container the proof runs in", "")
install = next((r for n, r in steps.items() if n.startswith("Install it with pacman")), "")
for text in (build, install):
    for line in text.splitlines():
        if line.lstrip().startswith("#"):
            continue
        for m in re.finditer(r'(sudo\s+)?podman\s+(\S+)', line):
            print(("sudo" if m.group(1) else "bare") + " " + m.group(2))
PY2
)"
check "every podman call of the proof steps runs under sudo" "" "$(printf '%s\n' "$podman_calls" | grep '^bare' || true)"
check "the pull, inspect and build calls are under sudo" "3" "$(printf '%s\n' "$podman_calls" | grep -cE '^sudo (pull|image|build)' | tr -d ' ')"
check "the run of the proof is under sudo" "1" "$(printf '%s\n' "$podman_calls" | grep -cE '^sudo run' | tr -d ' ')"
check "the workflow reads the digest through the helper" "1" "$(grep -c 'scripts/package/pacman/image-digest.sh' "$WF" | tr -d ' ')"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
