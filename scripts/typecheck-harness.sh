#!/usr/bin/env bash
#
# Type-checks the generated XCUITest harness against every SDK it is written
# for: `storescreens setup` writes the same template into iOS, watchOS and
# macOS UI-test targets, so platform-specific API has to stay behind #if.
# Skips an SDK the selected Xcode does not have.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="$ROOT/Sources/storescreens-cli/Resources/ScreenshotTests.swift.template"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

sed 's/{{SCREENSHOT_CALLS}}/        takeScreenshot(named: "Home")/' "$TEMPLATE" > "$WORK/ScreenshotTests.swift"

status=0
for spec in \
    "iphonesimulator arm64-apple-ios17.0-simulator" \
    "watchsimulator arm64-apple-watchos10.0-simulator" \
    "macosx arm64-apple-macos14.0"; do
    read -r sdk target <<< "$spec"
    if ! platform="$(xcrun --sdk "$sdk" --show-sdk-platform-path 2>/dev/null)"; then
        echo "skip $sdk: not installed"
        continue
    fi
    frameworks="$platform/Developer/Library/Frameworks"
    libraries="$platform/Developer/usr/lib"
    if xcrun --sdk "$sdk" swiftc -typecheck -target "$target" \
        -F "$frameworks" -I "$libraries" -L "$libraries" \
        "$WORK/ScreenshotTests.swift"; then
        echo "ok $sdk"
    else
        echo "FAILED $sdk"
        status=1
    fi
done
exit $status
