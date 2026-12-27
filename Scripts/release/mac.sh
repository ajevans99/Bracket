#!/bin/bash
# Makes the Mac download: builds Bracket signed with Developer ID, has Apple notarize it, and zips it.
#
#   Scripts/release/mac.sh [--build-number N] [--draft]
#
# Writes Bracket-<version>.zip and Bracket-<version>-dSYMs.zip to $RELEASE_DIR/dist (.build/release
# by default). --draft also puts them in a draft GitHub release. Only maintainers can see a draft.
# Publishing it tags this commit.
#
# This runs on your Mac rather than in CI, so GitHub never holds the certificate. It signs with the
# Developer ID Application certificate in your keychain, and notarizes with the account in Xcode >
# Settings > Apple Accounts. The team is APPLE_TEAM_ID. The build number is the number of commits
# unless you pass one.
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

usage="usage: Scripts/release/mac.sh [--build-number N] [--draft]"
team=${APPLE_TEAM_ID:-VSK4YJB7D8}
build_number=
draft=false
while [ $# -gt 0 ]; do
    case $1 in
    --build-number) build_number=${2:?$usage}; shift 2 ;;
    --draft) draft=true; shift ;;
    *) die "$usage" ;;
    esac
done
cd "$REPO_ROOT"
[ -n "$build_number" ] || build_number=$(git rev-list --count HEAD)
require_release_xcode

version=$(Scripts/release/version.sh | sed -n 's/^version=//p')
tag=v$version
commit=$(git rev-parse HEAD)

# Find out now rather than after the build.
if $draft; then
    [ -z "$(git status --porcelain)" ] || die "Commit your changes first. The release tags the commit it's built from."
    gh api "repos/{owner}/{repo}/commits/$commit" --silent || die "Push ${commit:0:7} first. The release tags it."
    is_draft=$(gh release view "$tag" --json isDraft --jq .isDraft 2>/dev/null || true)
    [ "$is_draft" != false ] || die "$tag is already published. Raise MARKETING_VERSION in Config/Project.xcconfig."
fi

directory=$RELEASE_DIR/mac-download
archive=$directory/Bracket.xcarchive
dist=$RELEASE_DIR/dist
rm -rf "$directory" "$dist"
mkdir -p "$directory" "$dist"
note "Bracket $version ($build_number) from ${commit:0:7}"

# Exporting signs the app, so the archive is only signed ad hoc, to record its entitlements.
begin_group "Archive"
xcodebuild archive \
    -project Bracket.xcodeproj -scheme Bracket -configuration Release \
    -destination "generic/platform=macOS" -archivePath "$archive" \
    -derivedDataPath "$RELEASE_DIR/DerivedData" -onlyUsePackageVersionsFromResolvedFile \
    -quiet CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
    PROVISIONING_PROFILE_SPECIFIER= "CURRENT_PROJECT_VERSION=$build_number"
end_group

begin_group "Sign and notarize"
options=$directory/ExportOptions.plist
cp Config/ExportOptions-DeveloperID.plist "$options"
plutil -insert teamID -string "$team" "$options"
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
    -allowProvisioningUpdates -quiet 2> >(grep -v ' Progress ' >&2)
# This fails until Apple has finished, usually within a few minutes.
attempts=60
until result=$(xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$directory/notarized" 2>&1); do
    attempts=$((attempts - 1))
    [ "$attempts" -gt 0 ] || die "Apple hasn't notarized the app. Xcode says: $result"
    note "Waiting for Apple…"
    sleep 30
done
end_group

ditto -c -k --norsrc --noextattr --keepParent "$directory/notarized/Bracket.app" "$dist/Bracket-$version.zip"
ditto -c -k --norsrc --noextattr --keepParent "$archive/dSYMs" "$dist/Bracket-$version-dSYMs.zip"

# Check what people get: the app as it comes out of the zip.
ditto -x -k "$dist/Bracket-$version.zip" "$directory/unzipped"
app=$directory/unzipped/Bracket.app
codesign --verify --deep --strict "$app" || die "The app's signature is broken."
[ "$(codesign --display --entitlements - --xml "$app" 2>/dev/null |
    plutil -extract 'com\.apple\.security\.app-sandbox' raw -)" = true ] || die "The app isn't in the App Sandbox."
[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version" ] ||
    die "The app isn't version $version."
xcrun stapler validate -q "$app" || die "The app has no notarization ticket."
assessment=$(spctl --assess --type execute --verbose=2 "$app" 2>&1) || die "Gatekeeper rejects the app: $assessment"
grep -q "source=Notarized Developer ID" <<<"$assessment" || die "Gatekeeper doesn't see the app as notarized: $assessment"
note "Made $dist/Bracket-$version.zip. It's signed and notarized."

if $draft; then
    [ -z "$is_draft" ] || gh release delete "$tag" --yes
    gh release create "$tag" --draft --target "$commit" --title "Bracket $version" --generate-notes "$dist"/*.zip
    note "That's a draft, and it's private. When you publish it, Homebrew has it within the hour."
fi
