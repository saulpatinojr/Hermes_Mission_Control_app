#!/usr/bin/env bash
# Decides whether a workflow run is allowed to release to TestFlight.
#
# A release is allowed only when all three hold:
#   1. the run was started from a tag named ios-v<version>[-<suffix>],
#      e.g. ios-v0.1.0 or ios-v0.1.0-3 (the suffix tells builds of one
#      version apart);
#   2. <version> equals MARKETING_VERSION in project.yml at that commit;
#   3. the tagged commit is already on the main branch.
#
# Usage: release-guard.sh <project.yml> <main-ref>
# Reads GITHUB_REF_TYPE, GITHUB_REF_NAME and GITHUB_SHA. On success it
# writes "version=<version>" to $GITHUB_OUTPUT when that is set.
set -euo pipefail

project_file="${1:?usage: release-guard.sh <project.yml> <main-ref>}"
main_ref="${2:?usage: release-guard.sh <project.yml> <main-ref>}"
ref_type="${GITHUB_REF_TYPE:-}"
ref_name="${GITHUB_REF_NAME:-}"
commit="${GITHUB_SHA:-}"

refuse() {
  echo "::error::Release refused: $1" >&2
  exit 1
}

if [ "$ref_type" != "tag" ]; then
  refuse "releases run from a tag named ios-v<version>, not from a branch. Tag a commit on main and push the tag."
fi

tag_pattern='^ios-v([0-9]+\.[0-9]+\.[0-9]+)(-[0-9A-Za-z.]+)?$'
if [[ ! "$ref_name" =~ $tag_pattern ]]; then
  refuse "the tag '$ref_name' is not of the form ios-v<major>.<minor>.<patch>[-<suffix>]."
fi
tag_version="${BASH_REMATCH[1]}"

project_version="$(sed -n -E 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?([0-9]+\.[0-9]+\.[0-9]+)"?[[:space:]]*$/\1/p' "$project_file" | head -n 1)"
if [ -z "$project_version" ]; then
  refuse "could not read MARKETING_VERSION from $project_file."
fi
if [ "$tag_version" != "$project_version" ]; then
  refuse "the tag says version $tag_version but $project_file says $project_version."
fi

if [ -z "$commit" ]; then
  refuse "the commit to release is unknown."
fi
if ! git merge-base --is-ancestor "$commit" "$main_ref"; then
  refuse "commit $commit is not on main. Merge it first, then tag the commit on main."
fi

echo "Release allowed: $ref_name, version $project_version, commit $commit (on main)."
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "version=$project_version" >> "$GITHUB_OUTPUT"
fi
