#!/bin/bash
# Xcode Cloud runs this before each xcodebuild action.
#
# The Mac test run happens on Xcode Cloud's own Mac, which isn't one of the
# Macs in the development provisioning profile. macOS refuses to launch an
# app that claims profile-only entitlements (push, time-sensitive
# notifications) on a Mac the profile doesn't list ("Launchd job spawn
# failed"). The tests don't need push, so test builds leave those two out.
# Archives (what ships) keep the entitlements file as it is.
set -euo pipefail

cd "${CI_PRIMARY_REPOSITORY_PATH:-$(dirname "$0")/..}"

if [ "${CI_XCODEBUILD_ACTION:-}" = "build-for-testing" ]; then
    entitlements=Callback/Callback-macOS.entitlements
    for key in com.apple.developer.aps-environment com.apple.developer.usernotifications.time-sensitive; do
        # PlistBuddy, not plutil: plutil reads the dots in these keys as a path.
        /usr/libexec/PlistBuddy -c "Delete :$key" "$entitlements" 2>/dev/null || true
    done
    echo "$entitlements: push and time-sensitive entitlements removed for the test build"
fi
