#!/bin/bash
# Builds Bracket for the App Store and TestFlight, signed for distribution.
#
#   Scripts/release/appstore.sh [--build-number N] [--upload] [macOS] [iOS] [visionOS]
#
# With no platform, builds all three. Writes $RELEASE_DIR/<platform>/ (.build/release by default).
# --upload sends each build to App Store Connect instead of exporting a package.
#
# Apple holds the distribution certificate and signs in the cloud. To authenticate, set
# ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID to an App Store Connect API key with the Admin role;
# otherwise this uses the account in Xcode > Settings > Apple Accounts. The team is APPLE_TEAM_ID.
#
# App Store Connect rejects builds from a beta Xcode, so this refuses to run with one. Set
# DEVELOPER_DIR to choose an Xcode.
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

usage="usage: Scripts/release/appstore.sh [--build-number N] [--upload] [macOS] [iOS] [visionOS]"
team=${APPLE_TEAM_ID:-VSK4YJB7D8}
build_number=
destination="export"
platforms=()
while [ $# -gt 0 ]; do
    case $1 in
    --build-number) build_number=${2:?$usage}; shift 2 ;;
    --upload) destination=upload; shift ;;
    macOS | iOS | visionOS) platforms+=("$1"); shift ;;
    *) die "$usage" ;;
    esac
done
[ ${#platforms[@]} -gt 0 ] || platforms=(macOS iOS visionOS)
[ -z "$build_number" ] || [[ $build_number =~ ^[1-9][0-9]*(\.[0-9]+){0,2}$ ]] ||
    die "\"$build_number\" isn't a build number. Use up to three numbers, such as 12 or 12.1."

require_release_xcode

authentication=(-allowProvisioningUpdates)
if [ -n "${ASC_KEY_PATH:-}" ]; then
    authentication+=(-authenticationKeyPath "$ASC_KEY_PATH"
        -authenticationKeyID "${ASC_KEY_ID:?}" -authenticationKeyIssuerID "${ASC_ISSUER_ID:?}")
fi

for platform in "${platforms[@]}"; do
    directory=$RELEASE_DIR/$platform
    archive=$directory/Bracket.xcarchive
    rm -rf "$directory"
    mkdir -p "$directory"

    # Exporting signs the app, so the archive needs no certificate or profile. It's signed ad hoc to
    # record its entitlements, which exporting keeps. Xcode does that for the Mac app. For the others
    # it asks for a profile, so they're signed below.
    settings=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
    [ "$platform" = macOS ] || settings+=(CODE_SIGNING_ALLOWED=NO)
    [ -z "$build_number" ] || settings+=("CURRENT_PROJECT_VERSION=$build_number")

    begin_group "Archive for $platform"
    xcodebuild archive \
        -project "$REPO_ROOT/Bracket.xcodeproj" -scheme Bracket -configuration Release \
        -destination "generic/platform=$platform" -archivePath "$archive" \
        -derivedDataPath "$RELEASE_DIR/DerivedData" -onlyUsePackageVersionsFromResolvedFile \
        -quiet "${settings[@]}"
    if [ "$platform" != macOS ]; then
        app=$archive/Products/Applications/Bracket.app
        entitlements=$directory/AppGroup.entitlements
        group=$(plutil -extract BracketAppGroup raw "$app/Info.plist")
        sed "s/\$(BRACKET_APP_GROUP)/$group/" "$REPO_ROOT/Config/AppGroup.entitlements" >"$entitlements"
        codesign --sign - --entitlements "$entitlements" "$app/PlugIns/ViewJSON.appex" "$app"
    fi
    end_group

    options=$directory/ExportOptions.plist
    cp "$REPO_ROOT/Config/ExportOptions-AppStore.plist" "$options"
    plutil -replace destination -string "$destination" "$options"
    plutil -insert teamID -string "$team" "$options"

    begin_group "Sign and $destination for $platform"
    xcodebuild -exportArchive -archivePath "$archive" -exportPath "$directory/export" \
        -exportOptionsPlist "$options" "${authentication[@]}"
    end_group
    note "$platform: ${destination}ed."
done
