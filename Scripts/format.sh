#!/bin/sh
# Formats the Swift sources with swift-format, which ships with Xcode: nothing to install.
#
#   Scripts/format.sh           # rewrite files in place
#   Scripts/format.sh --lint    # report problems and fail without changing files (what CI runs)
#
# Settings are in .swift-format. Use the same Xcode as CI (27.3): other swift-format versions can
# format a few constructs differently.
set -eu
cd "$(dirname "$0")/.."

# Explicit paths keep swift-format out of build directories such as BracketCore/.build.
set -- "${1:-}" Bracket ViewJSON BracketCore/Package.swift BracketCore/Sources BracketCore/Tests

case "$1" in
--lint)
    shift
    exec xcrun swift-format lint --strict --recursive --parallel "$@"
    ;;
"")
    shift
    exec xcrun swift-format format --in-place --recursive --parallel "$@"
    ;;
*)
    echo "usage: Scripts/format.sh [--lint]" >&2
    exit 2
    ;;
esac
