#!/bin/bash
# Xcode Cloud runs this right after cloning. The Xcode project isn't in git
# (XcodeGen makes it from project.yml), so make it here, before Xcode Cloud
# looks for Callback.xcodeproj. XcodeGen's postGenCommand puts the committed
# Package.resolved in place, since Xcode Cloud won't resolve packages itself.
set -euo pipefail

cd "${CI_PRIMARY_REPOSITORY_PATH:-$(dirname "$0")/..}"

# The real Firebase config, from a secret environment variable in the
# workflow (base64 of GoogleService-Info.plist). Without it the app builds
# with the placeholder and sends no crash reports.
if [ -n "${GOOGLE_SERVICE_INFO_PLIST:-}" ]; then
    echo "$GOOGLE_SERVICE_INFO_PLIST" | base64 --decode > Callback/GoogleService-Info.plist
    plutil -lint Callback/GoogleService-Info.plist
fi

if ! command -v xcodegen >/dev/null; then
    HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install xcodegen
fi
xcodegen --version
xcodegen generate
