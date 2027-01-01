#!/bin/bash
# Tests, builds, bundles and signs build/LiquidSnap.app.
# Set SIGN_IDENTITY to choose a certificate; otherwise the first Apple Development one is used.
# SIGN_IDENTITY=- signs without one, as the download does. UNIVERSAL=1 builds for Apple silicon and Intel.
set -euo pipefail
cd "$(dirname "$0")/.."

identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: .*\)"/\1/p' | head -n 1)}"
if [[ -z "$identity" ]]; then
    echo "No Apple Development certificate found. In Xcode > Settings > Accounts, add your Apple ID" >&2
    echo "and create one under Manage Certificates. Ad-hoc signing is refused on purpose: macOS can" >&2
    echo "forget Accessibility and Screen Recording permission after each rebuild." >&2
    exit 1
fi

swift test
options=(-c release)
if [[ "${UNIVERSAL:-}" == 1 ]]; then options+=(--arch arm64 --arch x86_64); fi
swift build "${options[@]}" --product LiquidSnap
app=build/LiquidSnap.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -R Support/Languages/*.lproj "$app/Contents/Resources/"
cp "$(swift build "${options[@]}" --show-bin-path)/LiquidSnap" "$app/Contents/MacOS/"
cp Support/Info.plist "$app/Contents/"
swift scripts/make-icon.swift build/AppIcon.iconset
iconutil --convert icns --output "$app/Contents/Resources/AppIcon.icns" build/AppIcon.iconset
codesign --force --options runtime --entitlements Support/LiquidSnap.entitlements --sign "$identity" "$app"
codesign --verify --strict "$app"
echo "Built $app"
