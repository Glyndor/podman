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

rm -f "$WORK/runner/rebuild/"*
rc="$(run_compare)"
check "a package missing from the rebuild fails the comparison" "1" "$rc"
check "the package missing from the rebuild is named in the failure" "yes" "$(grep -q 'missing from the rebuild: podman-5.0.0+r1-1-x86_64.pkg.tar.zst' "$WORK/out" && echo yes || echo no)"

# the snapshot date read from the image label, with podman and sudo replaced by fakes
step_named() { # <file> <step name>
	python3 -I - "$1" "$2" <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
print(next(s["run"] for s in doc["jobs"]["test"]["steps"] if s.get("name") == sys.argv[2]))
PY
}
mkdir -p "$WORK/fakebin"
printf '#!/usr/bin/env bash\nexec "$@"\n' > "$WORK/fakebin/sudo"
cat > "$WORK/fakebin/podman" <<'SH'
#!/usr/bin/env bash
case "$1" in
	pull) echo fakeimage ;;
	image) echo "$FAKE_STAMP" ;;
	build) echo "built with $*" ;;
esac
SH
chmod +x "$WORK/fakebin/sudo" "$WORK/fakebin/podman"
step_named "$WF" "Build the Arch Linux container the proof runs in" > "$WORK/build.sh"

run_build() { # <image label>: prints the exit status and leaves the output in $WORK/out
	(cd "$HERE" && PATH="$WORK/fakebin:$PATH" FAKE_STAMP="$1" timeout 60 bash -e "$WORK/build.sh") > "$WORK/out" 2>&1
	echo "$?"
}
rc="$(run_build 20260115.1)"
check "an image labelled with a date builds the container" "0" "$rc"
check "the date of the label is the snapshot the build uses" "yes" "$(grep -q 'SNAPSHOT=2026/01/15' "$WORK/out" && echo yes || echo no)"
rc="$(run_build not-a-date)"
check "an image label without a date stops the build" "1" "$rc"
check "the label without a date is named in the failure" "yes" "$(grep -q 'no snapshot date in the image label: not-a-date' "$WORK/out" && echo yes || echo no)"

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
# the run of the proof takes no hosts file from the outer container: its probes must reach this machine, not the runner
proof_run="$(python3 -I - "$WF" <<'PY3'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
print(next(s.get("run", "") for s in doc["jobs"]["test"]["steps"] if str(s.get("name", "")).startswith("Install it with pacman")))
PY3
)"
check "the run of the proof has --no-hosts in its own command" "1" "$(printf '%s' "$proof_run" | tr -d '\\' | tr '\n' ' ' | grep -oE 'sudo podman run [^;&|]*' | grep -c -- '--no-hosts' | tr -d ' ')"
check "the workflow reads the digest through the helper" "1" "$(grep -c 'scripts/package/pacman/image-digest.sh' "$WF" | tr -d ' ')"

# the upstream fetch of each build: the commit the plan resolved must be the one fetched, and the refusal names its build
fetch_fn() { # <job>: prints the fetch function of that job's step
	python3 -I - "$WF" "$1" <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
run = next(s["run"] for s in doc["jobs"][sys.argv[2]]["steps"] if s.get("name") == "Fetch the upstream tags and verify their signatures")
lines = run.splitlines()
end = lines.index("}")
print("\n".join(lines[: end + 1]))
PY
}
mkdir -p "$WORK/fetchbin" "$WORK/fetch/scripts/upstream"
cat > "$WORK/fetchbin/git" <<'SH'
#!/usr/bin/env bash
case "$1" in
	clone) mkdir -p "${@: -1}" ;;
	-C) echo "$FAKE_HEAD" ;;
esac
SH
cat > "$WORK/fetch/scripts/upstream/verify-tag.sh" <<'SH'
#!/usr/bin/env bash
echo "$FAKE_TAG_COMMIT"
SH
chmod +x "$WORK/fetchbin/git"
fetch_run() { # <job file> <tag commit> <plan commit>: prints the exit status and leaves the output in $WORK/out
	(cd "$WORK/fetch" && PATH="$WORK/fetchbin:$PATH" RUNNER_TEMP="$WORK/fetch-runner" FAKE_HEAD="$2" FAKE_TAG_COMMIT="$2" timeout 30 bash -c 'set -e; . "$1"; fetch podman podman v5.0.0 "$2"' _ "$1" "$3") > "$WORK/out" 2>&1
	echo "$?"
}
for job in build rebuild; do
	fetch_fn "$job" > "$WORK/fetch-$job.sh"
	word=first; [ "$job" = rebuild ] && word=second
	check "the $job job fetches the commit the plan resolved" "0" "$(fetch_run "$WORK/fetch-$job.sh" aaaa aaaa)"
	check "the $job job refuses a tag moved after the plan" "1" "$(fetch_run "$WORK/fetch-$job.sh" bbbb aaaa)"
	check "the refusal of the $job job names the $word build" "yes" "$(fetch_run "$WORK/fetch-$job.sh" bbbb aaaa >/dev/null; grep -q "the $word build would not use" "$WORK/out" && echo yes || echo no)"
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
