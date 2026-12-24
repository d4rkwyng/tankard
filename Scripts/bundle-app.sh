#!/bin/bash
# Builds Tankard.app from the SwiftPM TankardApp target. Command Line Tools
# only: no Xcode project, no asset catalog, no actool.
#
#   Scripts/bundle-app.sh                 host architecture, ad-hoc signed
#   Scripts/bundle-app.sh --universal     x86_64 + arm64 in one binary
#   Scripts/bundle-app.sh --arch x86_64   one specific architecture
#   Scripts/bundle-app.sh --no-sign       leave it unsigned (release.sh signs)
#   Scripts/bundle-app.sh --out DIR       where Tankard.app goes (default: dist)
#
# --universal first tries one multi-arch `swift build`. Newer SwiftPM does
# that under the CLT alone; SwiftPM 6.0 (CLT 16.x, as on the macOS 14 VM)
# hands multi-arch builds to xcbuild, which ships only with Xcode. Then the
# script builds each architecture on its own and joins them with lipo.
#
# Version: TANKARD_VERSION (the release workflow sets it from the tag), else
# TankardVersion.source (Sources/TankardCore/Version.swift). The app reports
# its Info.plist version (TankardVersion.string), so a build with another
# TANKARD_VERSION (the self-update e2e's) is that version throughout.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=dist
SIGN=adhoc
ARCH_ARGS=()
UNIVERSAL=0
while [ $# -gt 0 ]; do
    case "$1" in
        --universal) UNIVERSAL=1 ;;
        --arch) ARCH_ARGS+=(--arch "$2"); shift ;;
        --out) OUT=$2; shift ;;
        --no-sign) SIGN=none ;;
        -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
        *) echo "bundle-app.sh: unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

SOURCE_VERSION=$(sed -n 's/.*static let source = "\([^"]*\)".*/\1/p' Sources/TankardCore/Version.swift)
[ -n "$SOURCE_VERSION" ] || { echo "bundle-app.sh: no TankardVersion.source in Sources/TankardCore/Version.swift" >&2; exit 1; }
VERSION=${TANKARD_VERSION:-$SOURCE_VERSION}
# CFBundleVersion is the same string as the short version, so About says
# "Version 0.3.0" with no "(N)" build number after it.
BUILD=$VERSION

# 0.8.3: the sudo password helper (Sources/tankard-askpass). 0.8.8
# (gauntlet 3, B4): an app of its own, Contents/Helpers/TankardPassword.app,
# with an Info.plist that keeps it out of the Dock (LSUIElement) and its own
# bundle id; in Contents/MacOS it ran as Tankard and each dialog added a
# Tankard icon to the Dock.
HELPER=tankard-askpass
HELPER_APP_NAME=TankardPassword.app
LIPO_FROM=()
HELPER_LIPO_FROM=()
if [ $UNIVERSAL = 1 ]; then
    echo "==> swift build -c release --arch x86_64 --arch arm64"
    if swift build -c release --arch x86_64 --arch arm64 --product TankardApp \
        && swift build -c release --arch x86_64 --arch arm64 --product "$HELPER"; then
        BIN=$(swift build -c release --arch x86_64 --arch arm64 --show-bin-path)
    else
        echo "==> one multi-arch build isn't available here; building each architecture and joining them"
        for arch in x86_64 arm64; do
            swift build -c release --arch "$arch" --product TankardApp
            swift build -c release --arch "$arch" --product "$HELPER"
            LIPO_FROM+=("$(swift build -c release --arch "$arch" --show-bin-path)/TankardApp")
            HELPER_LIPO_FROM+=("$(swift build -c release --arch "$arch" --show-bin-path)/$HELPER")
        done
        BIN=$(swift build -c release --arch arm64 --show-bin-path) # resources are the same for both
    fi
else
    echo "==> swift build -c release ${ARCH_ARGS[*]:-}"
    swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} --product TankardApp
    swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} --product "$HELPER"
    BIN=$(swift build -c release ${ARCH_ARGS[@]+"${ARCH_ARGS[@]}"} --show-bin-path)
fi

APP="$OUT/Tankard.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# The app icon (Finder, Dock, About). Made by Scripts/make-icon.sh, committed.
[ -f Resources/AppIcon.icns ] || { echo "bundle-app.sh: missing Resources/AppIcon.icns" >&2; exit 1; }
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if [ ${#LIPO_FROM[@]} -gt 0 ]; then
    lipo -create "${LIPO_FROM[@]}" -output "$APP/Contents/MacOS/Tankard"
else
    cp "$BIN/TankardApp" "$APP/Contents/MacOS/Tankard"
fi
HELPER_APP="$APP/Contents/Helpers/$HELPER_APP_NAME"
HELPER_BIN="$HELPER_APP/Contents/MacOS/$HELPER"
mkdir -p "$HELPER_APP/Contents/MacOS" "$HELPER_APP/Contents/Resources"
if [ ${#HELPER_LIPO_FROM[@]} -gt 0 ]; then
    lipo -create "${HELPER_LIPO_FROM[@]}" -output "$HELPER_BIN"
else
    cp "$BIN/$HELPER" "$HELPER_BIN"
fi
chmod 755 "$HELPER_BIN"
# The dialog shows Tankard's icon.
cp Resources/AppIcon.icns "$HELPER_APP/Contents/Resources/AppIcon.icns"
# SwiftPM resource bundles (logo, demo data). The app looks for them in
# Contents/Resources; Bundle.main.bundleURL (the .app root) would break the
# code signature's sealing rules.
for b in tankard_TankardApp.bundle tankard_TankardAppModel.bundle; do
    if [ -d "$BIN/$b" ]; then
        cp -R "$BIN/$b" "$APP/Contents/Resources/"
    else
        echo "bundle-app.sh: missing $BIN/$b" >&2
        exit 1
    fi
done

# Localizations: SwiftUI's Text("...") and String(localized:) look in
# Bundle.main, and the app's language is picked from the main bundle's
# .lproj folders, so the generated Localizable.strings go there too.
LPROJ_FROM=$(find "$BIN/tankard_TankardApp.bundle" -maxdepth 3 -name 'en.lproj' -type d | head -1)
[ -n "$LPROJ_FROM" ] || { echo "bundle-app.sh: no localizations in tankard_TankardApp.bundle (run Scripts/l10n.py compile)" >&2; exit 1; }
LOCALIZATIONS=""
for d in "$(dirname "$LPROJ_FROM")"/*.lproj; do
    cp -R "$d" "$APP/Contents/Resources/"
    # The password dialog's words, in the helper's own bundle (0.8.8).
    cp -R "$d" "$HELPER_APP/Contents/Resources/"
    LOCALIZATIONS="$LOCALIZATIONS        <string>$(basename "$d" .lproj)</string>
"
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>net.mindtricks.tankard</string>
    <key>CFBundleName</key>
    <string>Tankard</string>
    <key>CFBundleDisplayName</key>
    <string>Tankard</string>
    <key>CFBundleExecutable</key>
    <string>Tankard</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
$LOCALIZATIONS    </array>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# 0.8.8: the password helper's own Info.plist. LSUIElement: never in the
# Dock or the app switcher; its own bundle id (the one release.sh signs it
# with), so macOS doesn't take it for a second Tankard.
cat > "$HELPER_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>net.mindtricks.tankard.askpass</string>
    <key>CFBundleName</key>
    <string>Tankard</string>
    <key>CFBundleDisplayName</key>
    <string>Tankard</string>
    <key>CFBundleExecutable</key>
    <string>$HELPER</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
$LOCALIZATIONS    </array>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST
plutil -lint "$HELPER_APP/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$HELPER_APP/Contents/PkgInfo"
SHORT=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
LONG=$(plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist")
[ "$SHORT" = "$LONG" ] || { echo "bundle-app.sh: CFBundleVersion ($LONG) must equal CFBundleShortVersionString ($SHORT)" >&2; exit 1; }
printf 'APPL????' > "$APP/Contents/PkgInfo"

# The SDK version in the binary decides which AppKit and SwiftUI behavior the
# app gets. Swift 6.4's `swift build` writes the deployment target (14.0)
# there, and an app marked 14.0 doesn't reopen its closed window on macOS 15
# and 26. The releases are built with Xcode 16.4, which writes 15.5.
RELEASE_SDK=15.5
sdks() { otool -arch all -l "$1" | awk '$1 == "sdk" { print $2 }'; }
for b in "$APP/Contents/MacOS/Tankard" "$HELPER_BIN"; do
    if sdks "$b" | grep -qE '^1[0-4](\.|$)'; then
        echo "==> ${b##*/}: SDK $(sdks "$b" | sort -u | tr '\n' ' ')-> $RELEASE_SDK"
        xcrun vtool -set-build-version macos 14.0 "$RELEASE_SDK" -replace -output "$b.sdk" "$b" 2>/dev/null
        mv "$b.sdk" "$b"
        chmod 755 "$b"
    fi
    [ -n "$(sdks "$b")" ] && ! sdks "$b" | grep -qE '^1[0-4](\.|$)' \
        || { echo "bundle-app.sh: ${b##*/} is marked as built with SDK $(sdks "$b" | tr '\n' ' ')" >&2; exit 1; }
done

if [ "$SIGN" = adhoc ]; then
    # Ad-hoc: no identity, no Gatekeeper approval. See the README's
    # quarantine note. No App Sandbox: brew can't run inside one.
    codesign -s - --force --deep "$APP"
    codesign --verify --deep --strict "$APP"
fi

[ "$(lipo -archs "$HELPER_BIN")" = "$(lipo -archs "$APP/Contents/MacOS/Tankard")" ] \
    || { echo "bundle-app.sh: $HELPER and Tankard have different architectures" >&2; exit 1; }
echo "==> $APP ($VERSION): $(lipo -archs "$APP/Contents/MacOS/Tankard"), signing: $SIGN"
