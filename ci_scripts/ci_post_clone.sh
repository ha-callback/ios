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
# Spaces, line breaks and quotes picked up when pasting are ignored.
if [ -n "${GOOGLE_SERVICE_INFO_PLIST:-}" ]; then
    encoded=$(printf '%s' "$GOOGLE_SERVICE_INFO_PLIST" | tr -d '[:space:]"')
    echo "GOOGLE_SERVICE_INFO_PLIST: ${#encoded} characters"
    if ! printf '%s' "$encoded" | base64 -D > Callback/GoogleService-Info.plist 2>/dev/null \
        || ! plutil -lint Callback/GoogleService-Info.plist >/dev/null; then
        echo "error: GOOGLE_SERVICE_INFO_PLIST isn't a base64-encoded plist." \
            "Copy it again with: base64 < Callback/GoogleService-Info.plist | pbcopy"
        exit 1
    fi
    echo "Callback/GoogleService-Info.plist: written from GOOGLE_SERVICE_INFO_PLIST"
fi

if ! command -v xcodegen >/dev/null; then
    HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install xcodegen
fi
xcodegen --version
xcodegen generate
