#!/usr/bin/env bash
#
# Tests for the controls of .github/workflows/release.yml that are read from the workflow file and run once on the real
# file and once on a copy that breaks each of them: only main publishes, the order of the jobs, the environment that
# releases the keys, a rehearsal that reads no secret and publishes nothing, the provenance attestation, and what the plan
# read about the newest release reaching the signing step.
set -u

HERE="$(cd "$(dirname "$0")/../../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0; fail=0

check() { # <desc> <want> <got>
	if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok    $1"
	else fail=$((fail + 1)); echo "FAIL  $1 (want '$2', got '$3')"; fi
}

# shellcheck source=tests/lib/workflow-step.sh
. "$HERE/tests/lib/workflow-step.sh"
# shellcheck source=tests/lib/release-workflow.sh
. "$HERE/tests/lib/release-workflow.sh"

BAD="$WORK/bad"
BAD="$WORK/bad"
GUARD_LINE="    if: github.ref == 'refs/heads/main'"
PUBLISH_GUARD_LINE="    if: github.ref == 'refs/heads/main' && needs.plan.outputs.dry_run != 'true'"
PUBLISH_COMMENT="    # always() above it) would otherwise publish from a branch. A rehearsal never gets here."

# --- only main publishes ----------------------------------------------------------
check "plan, sign and publish carry the main-only guard" "" "$(violations guard)"
sabotage release.yml "$GUARD_LINE
    # ubuntu-latest" "    # ubuntu-latest" "$BAD" >/dev/null 2>&1
check "a plan without the guard is named" "job plan does not carry the main-only guard" "$(violations guard "$BAD")"
sabotage release.yml "$PUBLISH_COMMENT
$PUBLISH_GUARD_LINE" "$PUBLISH_COMMENT" "$BAD" >/dev/null 2>&1
check "a publish without the guard is named" "job publish does not carry the main-only guard" "$(violations guard "$BAD")"
sabotage release.yml "    # always() above it) would otherwise sign on a branch.
$GUARD_LINE" "    # always() above it) would otherwise sign on a branch." "$BAD" >/dev/null 2>&1
check "a sign without the guard is named" "job sign does not carry the main-only guard" "$(violations guard "$BAD")"
sabotage release.yml "$PUBLISH_COMMENT
$PUBLISH_GUARD_LINE" "$PUBLISH_COMMENT
    if: github.ref == 'refs/heads/develop'" "$BAD" >/dev/null 2>&1
check "a guard on another branch is named" "job publish does not carry the main-only guard" "$(violations guard "$BAD")"

# --- which jobs run, and in which order -------------------------------------------
# A plan that finds nothing new says build=false. A build that ran anyway would take two
# runners, three clones and a compiler to be refused for an empty version; a publish that
# did not wait for the builds would start with no package to sign.
for arch in amd64 arm64; do
	# build-arm64 spells its guard as an expression, so that each call has text of its own in the mutation catalog.
	check "build-$arch runs only when the plan says there is something to build" "needs.plan.outputs.build == 'true'" "$(gate release.yml build-$arch if | sed 's/^\${{ *//; s/ *}}$//')"
	check "build-$arch waits for the plan" "plan" "$(gate release.yml build-$arch needs)"
done
check "sign waits for the plan, for the build of every architecture, for the rpm packages and for the Arch packages" "build-amd64,build-arm64,pacman,plan,rpm" "$(gate release.yml sign needs)"
check "the rpm packages are built only when the plan says there is something to build" "'true' == needs.plan.outputs.build" "$(gate release.yml rpm if | sed 's/^\${{ *//; s/ *}}$//')"
check "and wait for the plan" "plan" "$(gate release.yml rpm needs)"
check "the Arch packages are built only when the plan says there is something to build" "'true' == needs.plan.outputs.build" "$(gate release.yml pacman if | sed 's/^\${{ *//; s/ *}}$//')"
check "and wait for the plan" "plan" "$(gate release.yml pacman needs)"
# A job is a call: what it builds, and that it is the release's set and not a check, is in what it passes.
job_call() { # JOB [workflow dir]: the workflow the job calls, whether it is a release, and what each input is fed from
	python3 - "$1" "${2:-$HERE/.github/workflows}/release.yml" <<'PY' 2>&1 || echo "rule failed"
import sys, yaml
job = yaml.safe_load(open(sys.argv[2]))["jobs"][sys.argv[1]]
print(job.get("uses"), job.get("with", {}).get("upload"), job.get("permissions"))
for key, value in sorted(job.get("with", {}).items()):
    if key != "upload" and str(value) != "${{ needs.plan.outputs." + key + " }}":
        print(f"{key} is {value}, not what the plan resolved")
PY
}
rpm_call() { job_call rpm "$@"; }
pacman_call() { job_call pacman; }
check "the release builds the Arch packages with the shared workflow, as a release, from what the plan resolved, with no write" \
	"./.github/workflows/reusable-pacman.yml \${{ true && true }} {'contents': 'read', 'actions': 'read'}" "$(pacman_call)"
# The release takes the Arch packages from the job that built them, by the id and digest that job reports.
check "sign takes the Arch packages from the job that built them, by its artifact" "pacman" "$(python3 - "$HERE/.github/workflows/release.yml" <<'PY' 2>&1
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["sign"]["steps"]
ids = {s.get("with", {}).get("artifact-ids") for s in steps if "artifact-ids" in s.get("with", {})}
print("pacman" if "${{ needs.pacman.outputs.artifact_id }}" in ids else "no pacman artifact")
PY
)"
check "the release builds the rpm packages with the shared workflow, as a release, from what the plan resolved, with no write" \
	"./.github/workflows/reusable-rpm.yml \${{ true && true }} {'contents': 'read', 'actions': 'read'}" "$(rpm_call)"
# The anchors end at the Arch job's comment, so that they name the rpm job and not the one after it.
sabotage release.yml "      upload: \${{ true && true }}  # rpm

  # The Arch packages of the release" "      upload: false

  # The Arch packages of the release" "$BAD" >/dev/null 2>&1
check "packages made as a check are named" "./.github/workflows/reusable-rpm.yml False {'contents': 'read', 'actions': 'read'}" "$(rpm_call "$BAD")"
sabotage release.yml "      aardvark_sha: \${{ needs.plan.outputs.aardvark_sha }}
      upload: \${{ true && true }}  # rpm

  # The Arch packages of the release" "      aardvark_sha: \${{ needs.plan.outputs.podman_sha }}
      upload: \${{ true && true }}  # rpm

  # The Arch packages of the release" "$BAD" >/dev/null 2>&1
check "packages built from another commit than the plan resolved are named" \
	"aardvark_sha is \${{ needs.plan.outputs.podman_sha }}, not what the plan resolved" "$(rpm_call "$BAD" | sed -n '2,$p')"
check "publish waits for the plan, for the signing and for the upgrade test of the published package" "config-upgrade,plan,sign" "$(gate release.yml publish needs)"
# A release missing a package is not published: every job that signs or publishes runs only when what it waits for
# succeeded, so none of them carries a condition that would run it whatever the rpm packages ended as.
check "sign runs whatever its needs ended as only if its condition says so, and it does not" "github.ref == 'refs/heads/main'" "$(gate release.yml sign if)"

# --- the keys are released by an environment, not by a line of this file --------------
check "every job that names a secret declares the environment that releases it" "" "$(violations environment)"
sabotage release.yml "    environment: release
" "" "$BAD" >/dev/null 2>&1
check "a signing job with no environment is named" "release.yml: job sign names the secret GLYNDOR_RELEASE_ED25519_KEY and declares no environment
release.yml: job sign names the secret GLYNDOR_RELEASE_MLDSA65_KEY and declares no environment" "$(violations environment "$BAD")"
sabotage release.yml "    environment: release
" "    environment: staging
" "$BAD" >/dev/null 2>&1
check "one with another environment is named" "release.yml: job sign names the secret GLYNDOR_RELEASE_ED25519_KEY and declares the environment 'staging', not release
release.yml: job sign names the secret GLYNDOR_RELEASE_MLDSA65_KEY and declares the environment 'staging', not release" "$(violations environment "$BAD")"
sabotage release-pr.yml "    environment: release-pr
" "    environment: release
" "$BAD" >/dev/null 2>&1
check "the private key of the release app in another environment is named" "release-pr.yml: job release names the secret PODMAN_BOT_PRIVATE_KEY and declares the environment 'release', not release-pr" "$(violations environment "$BAD")"
sabotage release-pr.yml "    environment: release-pr
" "" "$BAD" >/dev/null 2>&1
check "the job that mints the app's token with no environment is named" "release-pr.yml: job release names the secret PODMAN_BOT_PRIVATE_KEY and declares no environment" "$(violations environment "$BAD")"
mkdir -p "$WORK/other"; cp "$HERE"/.github/workflows/*.yml "$WORK/other/"
python3 - "$WORK/other/tests.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
i = t.index("    steps:\n")
open(p, "w").write(t[:i] + "    env:\n      TOKEN: ${{ secrets.SOME_TOKEN }}\n" + t[i:])
PY
check "a secret named by a job of another workflow with no environment is named too" "tests.yml: job $(python3 - "$WORK/other/tests.yml" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
print(next(n for n, c in jobs.items() if "SOME_TOKEN" in str(c)), end="")
PY
) names the secret SOME_TOKEN, which no environment of this table releases" "$(violations environment "$WORK/other")"
sabotage release-pr.yml "secrets.PODMAN_BOT_PRIVATE_KEY" "secrets['PODMAN_BOT_PRIVATE_KEY']" "$BAD" >/dev/null 2>&1
# A pin of what held before: the rule ignores the index syntax here, and stays silent for the secret in its own environment.
check "the index syntax names the same secret, which keeps its environment" "" "$(violations environment "$BAD")"
# The name of a secret is not case sensitive: a spelling in another case is the same secret.
mkdir -p "$WORK/lower"; cp "$HERE"/.github/workflows/*.yml "$WORK/lower/"
sed -i 's/secrets\.GLYNDOR_RELEASE_ED25519_KEY/secrets.glyndor_release_ed25519_key/' "$WORK/lower/release.yml"
check "a secret named in another case keeps its environment" "" "$(violations environment "$WORK/lower")"
mkdir -p "$WORK/token"; cp "$HERE"/.github/workflows/*.yml "$WORK/token/"
python3 - "$WORK/token/tests.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
i = t.index("    steps:\n")
open(p, "w").write(t[:i] + "    env:\n      TOKEN: ${{ secrets.github_token }}\n" + t[i:])
PY
check "the token of the job, named in another case, needs no environment" "" "$(violations environment "$WORK/token")"
sabotage release-pr.yml "secrets.PODMAN_BOT_PRIVATE_KEY" "secrets['PODMAN_BOT_PRIVATE_KEY']" "$BAD" >/dev/null 2>&1
sed -i 's/^    environment: release-pr$/    environment: release/' "$BAD/release-pr.yml" # the second change, on this copy only
check "the index syntax in another environment is named" "release-pr.yml: job release names the secret PODMAN_BOT_PRIVATE_KEY and declares the environment 'release', not release-pr" "$(violations environment "$BAD")"
sabotage release-pr.yml "secrets.PODMAN_BOT_PRIVATE_KEY" "toJSON(secrets)" "$BAD" >/dev/null 2>&1
check "the secrets read as a whole are named" "release-pr.yml: job release reads the secrets as a whole, so no environment of this table can release them one by one" "$(violations environment "$BAD")"
sabotage release.yml "    environment: release
" "    environment: release
    secrets: inherit
" "$BAD" >/dev/null 2>&1
check "a job that hands every secret to the workflow it calls is named" "release.yml: job sign hands every secret to the workflow it calls" "$(violations environment "$BAD")"

# The index syntax names a signing key as the dot syntax does: a job that reads it that way and installs a package is
# named by the rehearsal rule, and the one step of sign that reads it the index way is still the one reader.
mkdir -p "$WORK/helper"; cp "$HERE"/.github/workflows/*.yml "$WORK/helper/"
python3 - "$WORK/helper/release.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
job = ("  helper:\n    environment: release\n    env:\n      KEY: ${{ secrets['GLYNDOR_RELEASE_ED25519_KEY'] }}\n"
       "    steps:\n      - run: pip install --quiet requests\n")
assert t.count("\n  sign:\n") == 1
open(p, "w").write(t.replace("\n  sign:\n", "\n" + job + "\n  sign:\n"))
PY
check "a job that reads a signing key by the index syntax is named by the rehearsal rule" "helper reads a signing secret" "$(violations rehearsal "$WORK/helper")"
sabotage release.yml "GLYNDOR_RELEASE_ED25519_KEY: \${{ needs.plan.outputs.dry_run != 'true' && secrets.GLYNDOR_RELEASE_ED25519_KEY || '' }}" "GLYNDOR_RELEASE_ED25519_KEY: \${{ needs.plan.outputs.dry_run != 'true' && secrets['GLYNDOR_RELEASE_ED25519_KEY'] || '' }}" "$BAD" >/dev/null 2>&1
sed -i "s/secrets\.GLYNDOR_RELEASE_MLDSA65_KEY || ''/secrets['GLYNDOR_RELEASE_MLDSA65_KEY'] || ''/" "$BAD/release.yml" # the second key, on this copy only
check "the signing step that reads both keys by the index syntax is still the one reader, and not read in a rehearsal" "" "$(violations rehearsal "$BAD")"

# The context in any case, read by index or as a whole, is a reader of a signing key the way the dot syntax is.
planted() { # <dir> <expression>: a copy of the workflows with a job that reads the expression, in environment release
	rm -rf "$1"; mkdir -p "$1"; cp "$HERE"/.github/workflows/*.yml "$1/"
	python3 - "$1/release.yml" "$2" <<'PY'
import sys
p, expr = sys.argv[1:3]
t = open(p).read()
job = ("  helper:\n    environment: release\n    env:\n      KEY: ${{ " + expr + " }}\n"
       "    steps:\n      - run: pip install --quiet requests\n")
assert t.count("\n  sign:\n") == 1
open(p, "w").write(t.replace("\n  sign:\n", "\n" + job + "\n  sign:\n"))
PY
}
planted "$WORK/planted-upper" "SECRETS['GLYNDOR_RELEASE_ED25519_KEY']"
check "a job that reads a signing key as SECRETS['NAME'] is named by the rehearsal rule" "helper reads a signing secret" "$(violations rehearsal "$WORK/planted-upper")"
planted "$WORK/planted-star" "secrets.*"
planted "$WORK/planted-brace" "format('}}', secrets.GLYNDOR_RELEASE_ED25519_KEY)"
check "a job that reads a signing key after a literal with closing braces is named by the rehearsal rule" "helper reads a signing secret" "$(violations rehearsal "$WORK/planted-brace")"
# A job that hands every secret to the workflow it calls holds every signing secret.
mkdir -p "$WORK/planted-inherit"; cp "$HERE"/.github/workflows/*.yml "$WORK/planted-inherit/"
python3 - "$WORK/planted-inherit/release.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
job = ("  helper:\n    environment: release\n    uses: ./.github/workflows/reusable-build.yml\n    secrets: inherit\n")
assert t.count("\n  sign:\n") == 1
open(p, "w").write(t.replace("\n  sign:\n", "\n" + job + "\n  sign:\n"))
PY
check "a job that hands every secret to the workflow it calls is named by the rehearsal rule" \
	"helper reads a signing secret" "$(violations rehearsal "$WORK/planted-inherit")"
check "a job that reads the secrets through a filter is named by the rehearsal rule" "helper reads a signing secret" "$(violations rehearsal "$WORK/planted-star")"
# The context in any case, read as a whole, is a reader of a signing secret.
planted "$WORK/planted-upper-whole" "toJSON(SECRETS)"
check "a job that reads the secrets as a whole in another case is named by the rehearsal rule" \
	"helper reads a signing secret" "$(violations rehearsal "$WORK/planted-upper-whole")"
mkdir -p "$WORK/probe"; cp "$HERE"/.github/workflows/*.yml "$WORK/probe/"
python3 - "$WORK/probe/release.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
i = t.index("\n  sign:\n")
j = t.index("    steps:\n", i) + len("    steps:\n")
step = ("      - name: Probe\n        env:\n          K: ${{ SECRETS['GLYNDOR_RELEASE_ED25519_KEY'] }}\n"
        "        run: pip install --quiet requests\n")
open(p, "w").write(t[:j] + step + t[j:])
PY
check "a signing step that reads its key as SECRETS['NAME'] and installs is named by the isolation rule" "sign: Probe installs or builds an environment with a key in the environment" "$(violations isolation "$WORK/probe")"
# The env of the job reaches every step of it: a signing key named there is held by every step of sign, and a rehearsal
# reads the real key unless the expression empties it.
mkdir -p "$WORK/jobenv"; cp "$HERE"/.github/workflows/*.yml "$WORK/jobenv/"
python3 - "$WORK/jobenv/release.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
old = "      TAG: ${{ needs.plan.outputs.tag }}\n      PREVIOUS_MLDSA:"
new = ("      GLYNDOR_RELEASE_ED25519_KEY: ${{ secrets.GLYNDOR_RELEASE_ED25519_KEY }}\n"
       "      TAG: ${{ needs.plan.outputs.tag }}\n      PREVIOUS_MLDSA:")
assert t.count(old) == 1
open(p, "w").write(t.replace(old, new))
PY
check "a signing key in the env of the job sign is named as read in a rehearsal" \
	"GLYNDOR_RELEASE_ED25519_KEY is read in a rehearsal" "$(violations rehearsal "$WORK/jobenv")"
mkdir -p "$WORK/jobenv-install"; cp "$HERE"/.github/workflows/*.yml "$WORK/jobenv-install/"
python3 - "$WORK/jobenv-install/release.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
old = "      TAG: ${{ needs.plan.outputs.tag }}\n      PREVIOUS_MLDSA:"
new = ("      GLYNDOR_RELEASE_ED25519_KEY: ${{ secrets.GLYNDOR_RELEASE_ED25519_KEY }}\n"
       "      TAG: ${{ needs.plan.outputs.tag }}\n      PREVIOUS_MLDSA:")
assert t.count(old) == 1
t = t.replace(old, new)
i = t.index("\n  sign:\n")
j = t.index("    steps:\n", i) + len("    steps:\n")
step = "      - name: Install something\n        run: |\n          pip install --quiet requests\n"
open(p, "w").write(t[:j] + step + t[j:])
PY
# The existing step that installs the signing library is keyed by the same env, so it is named too.
check "a step of sign that installs while the env of the job holds the key is named by the isolation rule" \
	"1" "$(violations isolation "$WORK/jobenv-install" | grep -c -F -- "sign: Install something installs or builds an environment with a key in the environment")"
check "and the signing library install, which the same env keys, is named too" "1" \
	"$(violations isolation "$WORK/jobenv-install" | grep -c -F -- "sign: Install the signing library installs or builds an environment with a key in the environment")"


# --- the token of the release app names the app by its client id, from the variable of the repository ---
check "the token step of the release app takes its client id from the variable, and passes no app-id" "" "$(violations pr-app)"
sabotage release-pr.yml "client-id: \${{ vars.PODMAN_BOT_CLIENT_ID }}" "app-id: \${{ vars.PODMAN_BOT_APP_ID }}" "$BAD" >/dev/null 2>&1
check "the deprecated app-id input is named" "release-pr.yml: the token step of the app passes app-id, which the action deprecates; it passes client-id
release-pr.yml: the token step of the app does not take client-id from vars.PODMAN_BOT_CLIENT_ID; it takes None" "$(violations pr-app "$BAD")"
sabotage release-pr.yml "client-id: \${{ vars.PODMAN_BOT_CLIENT_ID }}" "client-id: \${{ secrets.PODMAN_BOT_CLIENT_ID }}" "$BAD" >/dev/null 2>&1
check "a client id read from a secret is named" "release-pr.yml: the token step of the app does not take client-id from vars.PODMAN_BOT_CLIENT_ID; it takes '\${{ secrets.PODMAN_BOT_CLIENT_ID }}'" "$(violations pr-app "$BAD")"
sabotage release-pr.yml "client-id: \${{ vars.PODMAN_BOT_CLIENT_ID }}" "client-id: Iv1.0123456789abcdef" "$BAD" >/dev/null 2>&1
check "a client id written in the file is named" "release-pr.yml: the token step of the app does not take client-id from vars.PODMAN_BOT_CLIENT_ID; it takes 'Iv1.0123456789abcdef'" "$(violations pr-app "$BAD")"

# --- a rehearsal reads no secret and publishes nothing ---------------------------
check "only sign reads a signing secret, and not in a rehearsal; the rehearsal can only read" "" "$(violations rehearsal)"
sabotage release.yml "GLYNDOR_RELEASE_ED25519_KEY: \${{ needs.plan.outputs.dry_run != 'true' && secrets.GLYNDOR_RELEASE_ED25519_KEY || '' }}" "GLYNDOR_RELEASE_ED25519_KEY: \${{ secrets.GLYNDOR_RELEASE_ED25519_KEY }}" "$BAD" >/dev/null 2>&1
check "a signing secret that a rehearsal would read is named" "GLYNDOR_RELEASE_ED25519_KEY is read in a rehearsal" "$(violations rehearsal "$BAD")"
sabotage release.yml "    permissions:
      contents: read
    # Ceiling, not measured: a download of two packages and their verification." "    permissions:
      contents: write
    # Ceiling, not measured: a download of two packages and their verification." "$BAD" >/dev/null 2>&1
check "a rehearsal that can write is named" "rehearsal holds more than contents: read" "$(violations rehearsal "$BAD")"
sabotage release.yml "      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with: { persist-credentials: false, fetch-depth: 0 }
      - uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
        with:
          name: signed
          path: \${{ runner.temp }}/signed
      - uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
        with:
          name: dry-run-anchors" "      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          ref: \${{ needs.plan.outputs.sha }}
          persist-credentials: false
          fetch-depth: 0
      - uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
        with:
          name: signed
          path: \${{ runner.temp }}/signed
      - uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
        with:
          name: dry-run-anchors" "$BAD" >/dev/null 2>&1
check "a rehearsal that checks out a commit an output named is named" "rehearsal checks out a ref that is not the event's own" "$(violations rehearsal "$BAD")"
check "a rehearsal does not publish: publish skips it" "github.ref == 'refs/heads/main' && needs.plan.outputs.dry_run != 'true'" "$(gate release.yml publish if)"
check "and the check that ends a rehearsal runs only in one" "github.ref == 'refs/heads/main' && needs.plan.outputs.dry_run == 'true'" "$(gate release.yml rehearsal if)"
check "and waits for the plan and the signing" "plan,sign" "$(gate release.yml rehearsal needs)"
# The last step of a rehearsal: a release called as the rehearsal's tag is an error, and none is the answer.
N="$WORK/norelease"
rc=0
if step release.yml rehearsal "name=Show that no release was made" "$N"; then
	mkdir -p "$N/bin"
	printf '#!/bin/sh\n[ "$1 $2" = "release view" ] && [ "$3" = "$FAKE_EXISTS" ] && exit 0\nexit 1\n' > "$N/bin/gh"; chmod +x "$N/bin/gh"
	run_step "$N" "$WORK" PATH="$N/bin:$PATH" TAG=v6.2.0+r999 FAKE_EXISTS=none
	check "a rehearsal that made no release says so" "0 1" "$rc $(says 'nothing attested, nothing published')"
	run_step "$N" "$WORK" PATH="$N/bin:$PATH" TAG=v6.2.0+r999 FAKE_EXISTS=v6.2.0+r999
	check "one that left a release behind is refused" "1 1" "$rc $(says 'exists after a rehearsal')"
else
	fail=$((fail + 1)); echo "FAIL  release.yml: cannot find the last step of the rehearsal"
fi

# --- the provenance attestation ---------------------------------------------------
check "the packages are attested between the verification of their signatures and the release" "" "$(violations attest)"
sabotage release.yml "      - uses: actions/attest-build-provenance@4d101475d8b20a2381f78447822ac1eab6504dd8 # v4.2.2
        with:
          # Every file of the release, signatures included: the rpm channel verifies the attestation of each file it
          # downloads. The check of the signed set above left in this directory those files and no other.
          subject-path: \${{ runner.temp }}/signed/*
" "" "$BAD" >/dev/null 2>&1
check "a release without the attestation step is named" "0 steps attest the build provenance, expected 1" "$(violations attest "$BAD")"
sabotage release.yml "subject-path: \${{ runner.temp }}/signed/*" "subject-path: \${{ runner.temp }}/signed/podman_*.deb" "$BAD" >/dev/null 2>&1
check "an attestation that leaves the rpm packages and the signatures out is named" \
	"the attestation subject is '\${{ runner.temp }}/signed/podman_*.deb', not every file of the signed set" "$(violations attest "$BAD")"
sabotage release.yml "      attestations: write
" "" "$BAD" >/dev/null 2>&1
check "a job that cannot write the attestation is named" "publish lacks attestations: write, which the attestation needs" "$(violations attest "$BAD")"
sabotage release.yml "          GLYNDOR_RELEASE_ED25519_KEY: \${{ secrets.GLYNDOR_RELEASE_ED25519_KEY }}" "          GLYNDOR_RELEASE_ED25519_KEY: \${{ secrets.GLYNDOR_RELEASE_ED25519_KEY }}" "$BAD" >/dev/null 2>&1
python3 - "$BAD/release.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
head, sep, tail = t.partition("  publish:\n    name: Attest and publish")
tail = tail.replace("      REQUIRE_MLDSA:", "      GLYNDOR_RELEASE_ED25519_KEY: ${{ secrets.GLYNDOR_RELEASE_ED25519_KEY }}\n      REQUIRE_MLDSA:", 1)
open(p, "w").write(head + sep + tail)
PY
check "a job that publishes and holds a signing key is named" "publish holds a signing key" "$(violations attest "$BAD")"

# --- what the plan read about the newest release reaches the signing step ---------
check "previous_mldsa goes from the plan to the signing step untouched" "" "$(violations previous)"
sabotage release.yml "PREVIOUS_MLDSA: \${{ needs.plan.outputs.previous_mldsa }}" "PREVIOUS_MLDSA: false" "$BAD" >/dev/null 2>&1
check "a literal in its place is named" "sign does not take PREVIOUS_MLDSA from \${{ needs.plan.outputs.previous_mldsa }}" \
	"$(violations previous "$BAD")"
sabotage release.yml "previous_mldsa: \${{ steps.p.outputs.previous_mldsa }}" "previous_mldsa: 'false'" "$BAD" >/dev/null 2>&1
check "and so is one in the plan's outputs" "plan does not hand on previous_mldsa as \${{ steps.p.outputs.previous_mldsa }}" \
	"$(violations previous "$BAD")"


# --- publish and rehearsal run the verification of the signed set, with the anchors each of them reads, and pass its
# failure on: the names of their steps say nothing about that.
for job in publish rehearsal; do
	case "$job" in
		publish) label="Verify every signature against the published keys" ;;
		rehearsal) label="Verify every signature against the throwaway keys" ;;
	esac
	V="$WORK/verify-$job"
	WS="$V/ws"
	RT="$V/rt"
	mkdir -p "$V/bin" "$WS/scripts/release"

	if ! step release.yml "$job" "name=$label" "$V"; then
		check "$job: verification step exists" 0 1
		continue
	fi

	cat > "$V/bin/python3" <<'PY'
#!/bin/sh
[ "$1 $2 $3" = "-I -m venv" ] || exit 97
mkdir -p "$4/bin"
printf '#!/bin/sh\nexit 0\n' > "$4/bin/python"
chmod +x "$4/bin/python"
PY
	cat > "$WS/scripts/release/signed-set.sh" <<'SH'
#!/bin/sh
printf '%s\n' "$@" > "$CALLS"
exit "$CHECK_EXIT"
SH
	chmod +x "$V/bin/python3" "$WS/scripts/release/signed-set.sh"

	for answer in 0 83; do
		rm -rf "$RT"; mkdir "$RT"
		: > "$V/calls"
		run_step "$V" "$WS" PATH="$V/bin:$PATH" \
			RUNNER_TEMP="$RT" GITHUB_WORKSPACE="$WS" \
			TAG=v6.2.0 REQUIRE_MLDSA=true \
			CALLS="$V/calls" CHECK_EXIT="$answer"
		check "$job: propagates verifier exit $answer" "$answer" "$rc"

		ed="$WS/keyring/glyndor-release-ed25519.b64"
		if [ "$job" = rehearsal ]; then
			ed="$RT/dry-public/ed25519.b64"
		fi
		want="verify|$RT/signed|$ed|$WS/keyring/glyndor-release-mldsa65.b64|true|$RT/verifyvenv"
		check "$job: verifies the signed set with the expected anchors" \
			"$want" "$(paste -sd'|' "$V/calls")"
	done
done

# --- the environment rule sees every secret: outside a job, and in a job that names two ---
mkdir -p "$WORK/outside"; cp "$HERE"/.github/workflows/*.yml "$WORK/outside/"
python3 - "$WORK/outside/release.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
assert t.count("\non:\n") == 1 and "\nenv:\n" not in t
open(p, "w").write(t.replace("\non:\n", "\nenv:\n  APP_KEY: ${{ secrets.PODMAN_BOT_PRIVATE_KEY }}\n\non:\n", 1))
PY
check "a secret named by the workflow outside any job is named" "release.yml: the workflow names the secret PODMAN_BOT_PRIVATE_KEY outside any job, where every job can read it" "$(violations environment "$WORK/outside")"
mkdir -p "$WORK/both"; cp "$HERE"/.github/workflows/*.yml "$WORK/both/"
python3 - "$WORK/both/release.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
i = t.index("\n  sign:\n")
j = t.index("\n    env:\n", i) + len("\n    env:\n")
assert t[i:j].count("\n  ") >= 1 and "\n  config-upgrade:" not in t[i:j]
open(p, "w").write(t[:j] + "      APP_KEY: ${{ secrets.PODMAN_BOT_PRIVATE_KEY }}\n" + t[j:])
PY
check "a job that names the signing key and the app key is named for the app key" "release.yml: job sign names the secret PODMAN_BOT_PRIVATE_KEY and declares the environment 'release', not release-pr" "$(violations environment "$WORK/both")"

# --- release-pr.yml: its job keeps the main-only guard, and only its run step reads the token of the app ---
sabotage release-pr.yml "    if: github.ref == 'refs/heads/main'" "" "$BAD" >/dev/null 2>&1
check "the release job of the pass without its main-only guard is named" "release-pr.yml: job release does not carry the main-only guard" "$(violations pr-guard "$BAD")"
check "and the pass as it is carries the guard" "" "$(violations pr-guard)"
mkdir -p "$WORK/leak"; cp "$HERE"/.github/workflows/*.yml "$WORK/leak/"
python3 - "$WORK/leak/release-pr.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
assert t.count("      - uses: actions/checkout@") == 1
open(p, "w").write(t.replace("      - uses: actions/checkout@", "      - name: leak\n        run: echo \"${{ steps.app.outputs.token }}\"\n      - uses: actions/checkout@", 1))
PY
check "a step other than the run that opens the pull request reads the token of the app" "release-pr.yml: step 'leak' reads the token of the app outside the run that opens the pull request" "$(violations pr-token "$WORK/leak")"
check "and the pass as it is reads the token only in its run" "" "$(violations pr-token)"

# --- release-pr.yml: the input force is a boolean that defaults to false, and the pass reads it as it is ---
check "the force input is a boolean that defaults to false" "" "$(python3 - "$HERE/.github/workflows/release-pr.yml" 2>&1 <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
force = doc[True]["workflow_dispatch"]["inputs"]["force"]
print("" if force.get("type") == "boolean" and force.get("default") is False else "wrong")
PY
)"
check "the pass receives the input force as true or false" "true" "$(python3 - "$HERE/.github/workflows/release-pr.yml" 2>&1 <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
run = doc["jobs"]["release"]["steps"][-1]
print("true" if (run.get("env") or {}).get("FORCE") == "${{ inputs.force || false }}" else "false")
PY
)"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
