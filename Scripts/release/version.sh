#!/bin/bash
# Checks a release tag against MARKETING_VERSION in Config/Project.xcconfig, which is the source of
# truth for the version, and prints key=value lines (the format of $GITHUB_OUTPUT).
#
#   Scripts/release/version.sh v1.0.0        # the tag must match MARKETING_VERSION
#   Scripts/release/version.sh v1.0.0-beta.1 # a beta of 1.0.0
#   Scripts/release/version.sh               # no tag: the current version
#
# Prints version (MAJOR.MINOR.PATCH, what App Store Connect shows) and prerelease (true or false).
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

[ $# -le 1 ] || die "usage: Scripts/release/version.sh [vMAJOR.MINOR.PATCH[-PRERELEASE]]"
tag=${1:-}

number='(0|[1-9][0-9]*)'
version=$(sed -nE 's/^MARKETING_VERSION *= *([^ ]+) *$/\1/p' "$REPO_ROOT/Config/Project.xcconfig")
[[ $version =~ ^$number\.$number\.$number$ ]] ||
    die "Config/Project.xcconfig must set MARKETING_VERSION once, to MAJOR.MINOR.PATCH; found \"$version\"."

prerelease=false
if [ -n "$tag" ]; then
    [[ $tag =~ ^v($number\.$number\.$number)(-[0-9A-Za-z.-]+)?$ ]] ||
        die "\"$tag\" isn't a release tag. Use v1.0.0, or v1.0.0-beta.1 for a beta."
    [ "${BASH_REMATCH[1]}" = "$version" ] ||
        die "Tag $tag is for ${BASH_REMATCH[1]}, but MARKETING_VERSION is $version. Change MARKETING_VERSION in Config/Project.xcconfig and tag that commit, or fix the tag."
    [ -z "${BASH_REMATCH[5]}" ] || prerelease=true
fi

echo "version=$version"
echo "prerelease=$prerelease"
