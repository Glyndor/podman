#!/usr/bin/env bash
#
# The plan step of .github/workflows/release.yml: decides whether this run builds a release, what it is
# named, and the commit and the upstream tags every later job uses. It runs in the job that plans, after
# the checkout, with the environment the step gives it (GH_TOKEN, GH_REPO, DRY_RUN, GITHUB_OUTPUT,
# RUNNER_TEMP). The workflow keeps only the call; its behaviour is tested by tests/workflows/release/release-plan.test.sh.
set -eo pipefail
w="$RUNNER_TEMP/plan"; mkdir -p "$w"
# The commit every later job of this run signs and tags: the one this job checked
# out, which is the one the event named. The build jobs check out the commit of
# the event, which is the same for the whole run, and the jobs that sign and
# publish check out this one by its id; nothing resolves a branch or a tag again,
# so a ref that moves during the run cannot change what is signed.
sha="$(git rev-parse HEAD)"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "the checkout is at '$sha', which is not a full commit id" >&2; exit 1; }
[ "$sha" = "$GITHUB_SHA" ] || { echo "the checkout is at $sha, not at $GITHUB_SHA" >&2; exit 1; }
echo "sha=$sha" >> "$GITHUB_OUTPUT"
for c in podman netavark aardvark-dns; do
  echo "$c $(bash scripts/upstream/latest-stable.sh "https://github.com/containers/$c.git")" >> "$w/fresh"
done
# How the package is built counts as a component: upstream tags cannot
# see a packaging fix, so without this one never produces a release.
echo "recipe $(bash scripts/build/recipe-id.sh)" >> "$w/fresh"
# The same goes for the packages: a change to how they are made (not to their tests) is a
# component too, and the record of a release carries the same id (signed-set.sh).
package_id="$(bash scripts/release/recipe-package.sh)" || { echo "the recipe of scripts/package cannot be read" >&2; exit 1; }
echo "recipe-package $package_id" >> "$w/fresh"
# Every tag the repository has, from git rather than from the release
# list: a tag can exist without a release, and a window of the newest
# releases would one day miss the revision the planner has to step past.
git ls-remote --tags "https://github.com/$GH_REPO.git" \
  | sed 's#.*refs/tags/##; s#\^{}$##' | sort -u > "$w/tags"
latest="$(bash scripts/upstream/read-released.sh "$w/released")"
# The assets of the newest release: plan-release asks whether it carries the files of every
# family this tree builds, so a release that predates a family is built once more. A list
# that cannot be read stops the run, the same as the release it is read from.
bash scripts/upstream/read-released.sh --assets "$latest" "$w/assets"
bash scripts/upstream/plan-release.sh "$w/fresh" "$w/released" "$w/tags" "$w/assets" > "$w/plan"
# A rehearsal builds whether or not something is new, under a version that no release has
# or will have: it is never published, and a name that cannot be a revision keeps it apart.
[ "${DRY_RUN:-}" != true ] || grep -q -x build=true "$w/plan" || printf 'build=true\ntag=%s+r999\n' "$(awk '$1 == "podman" {print $2}' "$w/fresh")" > "$w/plan"
cat "$w/plan" >> "$GITHUB_OUTPUT"
echo "dry_run=${DRY_RUN:-false}" >> "$GITHUB_OUTPUT"
# Whether the newest release carries the second signature, which the signing
# step reads as an alarm (see there). Written only when this run builds, from
# the list read above.
if [ "$(sed -n 's/^build=//p' "$GITHUB_OUTPUT")" = true ]; then
  previous_mldsa=false
  if grep -q '\.mldsa65\.sig$' "$w/assets"; then previous_mldsa=true; fi
  echo "previous_mldsa=$previous_mldsa" >> "$GITHUB_OUTPUT"
fi
# The package version is the tag without its leading v; the build
# workflow takes it as given, since an expression cannot strip it.
tag="$(sed -n 's/^tag=//p' "$GITHUB_OUTPUT")"
echo "version=${tag#v}" >> "$GITHUB_OUTPUT"
for c in podman netavark aardvark-dns; do
  echo "${c%-dns}=$(awk -v c="$c" '$1 == c {print $2}' "$w/fresh")" >> "$GITHUB_OUTPUT"
done
echo "recipe=$(awk '$1 == "recipe" {print $2}' "$w/fresh")" >> "$GITHUB_OUTPUT"
# The commit each tag points at right now, fixed here so both build
# jobs check out exactly this and an upstream tag moved in between
# cannot give the two architectures different sources.
for c in podman netavark aardvark-dns; do
  tag="$(awk -v c="$c" '$1 == c {print $2}' "$w/fresh")"
  sha="$(git ls-remote "https://github.com/containers/$c.git" "refs/tags/$tag^{}" | awk '{print $1}')"
  [ -n "$sha" ] || { echo "$c $tag is not an annotated tag upstream" >&2; exit 1; }
  echo "${c%-dns}_sha=$sha" >> "$GITHUB_OUTPUT"
done
cat "$w/fresh"
