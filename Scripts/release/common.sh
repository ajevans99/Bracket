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
