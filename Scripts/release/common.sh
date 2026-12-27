# Shared helpers for the release scripts. Source it from a script in this directory; don't run it.
# shellcheck shell=bash

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

# Where archives and packages go: RELEASE_DIR if set (the release workflow sets it under
# $RUNNER_TEMP), otherwise .build/release, which git ignores.
RELEASE_DIR=${RELEASE_DIR:-$REPO_ROOT/.build/release}

# Prints an error (as a workflow annotation on GitHub Actions) and exits.
die() {
    if [ "${GITHUB_ACTIONS:-}" = true ]; then
        echo "::error::$*" >&2
    else
        echo "error: $*" >&2
    fi
    exit 1
}

note() {
    echo "$*" >&2
}

# Collapsible log sections on GitHub Actions; plain headings elsewhere.
begin_group() {
    if [ "${GITHUB_ACTIONS:-}" = true ]; then echo "::group::$*"; else echo "== $*"; fi
}

end_group() {
    if [ "${GITHUB_ACTIONS:-}" = true ]; then echo "::endgroup::"; fi
}

# Refuses to run with a beta Xcode: App Store Connect rejects its builds, and downloads shouldn't
# depend on a beta SDK either. A beta's build number ends in a lowercase letter: 27C5035i, where a
# release is 27A9275.
require_release_xcode() {
    local build
    build=$(xcodebuild -version | awk '/Build version/ { print $3 }')
    [[ ! $build =~ [a-z]$ ]] ||
        die "Xcode $build is a beta. Set DEVELOPER_DIR to a release, such as /Applications/Xcode.app/Contents/Developer."
}
