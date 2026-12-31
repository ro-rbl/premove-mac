#!/bin/bash
# Assembles Premove.app around the premove-app binary.
#
#   Scripts/make-app.sh [debug|release] [destination folder]
#
# Defaults: release, and build/ in this folder. A Premove.app that is already in
# the destination is replaced. install.sh calls this with ~/Applications.
#
# SwiftPM cannot emit an app bundle, and an Xcode project just for a plist would
# bring INFOPLIST_KEY_* settings along — Xcode drops unknown ones silently, with
# no error and no warning. A directory, a plist and a codesign call are the
# whole job.
#
# Every value written here is READ BACK OUT of the finished bundle before this
# script reports success. A silently dropped key is indistinguishable from a
# working one until the app misbehaves at runtime, which is the entire reason
# that rule exists.
set -euo pipefail

CONFIGURATION="${1:-release}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
case "$CONFIGURATION" in
    debug|release) ;;
    *) echo "usage: Scripts/make-app.sh [debug|release] [destination folder]" >&2; exit 64 ;;
esac
DEST_DIR="${2:-$ROOT/build}"
mkdir -p "$DEST_DIR" || { echo "FAIL: cannot create $DEST_DIR" >&2; exit 1; }
DEST_DIR="$(cd "$DEST_DIR" && pwd -P)"
# Checked before anything is built or an older copy is removed.
[ -w "$DEST_DIR" ] || { echo "FAIL: no permission to write in $DEST_DIR" >&2; exit 1; }
APP="$DEST_DIR/Premove.app"

# A running app must not have its bundle replaced underneath it. Found by the
# exact path of its executable, so a copy somewhere else is left alone; and
# never quit from here, because it could be in the middle of a restore.
stop_if_running() {
    local pid path
    while read -r pid path; do
        if [ "$path" = "$APP/Contents/MacOS/Premove" ]; then
            echo "FAIL: $APP is running (process $pid)." >&2
            echo "      Quit it from its menu bar icon (Quit Premove), then run this again." >&2
            exit 1
        fi
    done < <(ps -axo pid=,comm=)
}
stop_if_running

# Assembled in a temporary folder, never in place. A folder that iCloud Drive
# syncs (often Desktop and Documents) tags bundles with com.apple.FinderInfo and
# com.apple.fileprovider.fpfs#P; codesign refuses anything carrying those
# ("resource fork, Finder information, or similar detritus not allowed"), and
# they come back fast enough to lose a race against stripping them.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/premove-stage.XXXXXX")"
STAGED_APP="$STAGE/Premove.app"
trap 'rm -r "$STAGE"' EXIT

BUNDLE_ID="com.premove.Premove"
BUNDLE_NAME="Premove"
VERSION="0.1.0"
ICON_NAME="Premove"
MIN_MACOS="14.0"

# PREMOVE_SCRATCH_PATH puts build products outside this tree. Needed when this
# folder is synced by iCloud Drive and "Optimize Mac Storage" has evicted files:
# the build reads one, iCloud downloads it, it changes mid-build, and the build
# stops with "was modified during the build", naming a different file each run.
SCRATCH_ARGS=()
if [ -n "${PREMOVE_SCRATCH_PATH:-}" ]; then
    SCRATCH_ARGS=(--scratch-path "$PREMOVE_SCRATCH_PATH")
fi

echo "Building premove-app ($CONFIGURATION). The first build can take a few minutes…"
if ! swift build --package-path "$ROOT" ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} --product premove-app -c "$CONFIGURATION" \
    > "$STAGE/build.log" 2>&1; then
    tail -30 "$STAGE/build.log" >&2
    echo "FAIL: swift build failed; the end of its output is above." >&2
    exit 1
fi
BINARY="$(swift build --package-path "$ROOT" ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} --product premove-app -c "$CONFIGURATION" --show-bin-path)/premove-app"
[ -x "$BINARY" ] || { echo "FAIL: no binary at $BINARY" >&2; exit 1; }

echo "Assembling in ${STAGE}…"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
cp "$BINARY" "$STAGED_APP/Contents/MacOS/$BUNDLE_NAME"

# The icon is RENDERED, not checked in: Scripts/make-icon.swift draws it and
# every size comes off the same code, so the 16pt one cannot drift from the
# 1024pt one the way hand-exported sets do.
echo "Rendering the icon…"
swift "$ROOT/Scripts/make-icon.swift" "$STAGE" >/dev/null
iconutil -c icns "$STAGE/Premove.iconset" -o "$STAGED_APP/Contents/Resources/$ICON_NAME.icns" \
    || { echo "FAIL: iconutil could not build the icns" >&2; exit 1; }

cat > "$STAGED_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>$BUNDLE_NAME</string>
    <key>CFBundleDisplayName</key><string>$BUNDLE_NAME</string>
    <key>CFBundleExecutable</key><string>$BUNDLE_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>CFBundleIconFile</key><string>$ICON_NAME</string>
    <!-- Asked once, the first time Premove reads which folder each Finder
         window shows (Accessibility does not say). Without this key macOS
         refuses the Apple Event without asking. -->
    <key>NSAppleEventsUsageDescription</key><string>Premove asks Finder which folder each window shows, so a restore can reopen Finder windows on the right folders.</string>
    <!-- Menu bar only: no Dock icon, no app switcher entry. -->
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

# Signing identity. This is load-bearing for Accessibility, not cosmetic.
#
# macOS ties a permission to the app's CODE IDENTITY. An ad-hoc signature gets a
# fresh code hash on every rebuild, so each rebuild silently invalidates the
# grant while the checkbox in System Settings stays ticked — the app reports
# "permission needed" and toggling it changes nothing.
#
# A real certificate has a stable identifier and team, so the grant survives
# rebuilds and has to be given once. The first Apple Development certificate in
# the keychain is used. PREMOVE_SIGN_IDENTITY names another one, or "-" for
# ad-hoc, which is also the fallback.
IDENTITY="${PREMOVE_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    # "|| true": finding no certificate is normal and must not end the script.
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -m1 '"Apple Develop' | sed -n 's/.*) \([0-9A-F]*\) ".*/\1/p' || true)"
fi
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
    echo "Signing with identity ${IDENTITY}"
else
    IDENTITY="-"
    echo "NOTE: signing ad-hoc, without a certificate. macOS forgets the Accessibility"
    echo "      permission after EVERY rebuild, because an ad-hoc signature changes each"
    echo "      time. The README says what to do about that."
fi

# Extended attributes copied along with a file can make codesign refuse it.
xattr -cr "$STAGED_APP"
if ! codesign --force --sign "$IDENTITY" --timestamp=none "$STAGED_APP" > "$STAGE/codesign.log" 2>&1; then
    cat "$STAGE/codesign.log" >&2
    echo "FAIL: codesign failed" >&2
    exit 1
fi

echo "Copying to ${APP}…"
stop_if_running   # it may have been opened during the build
if [ -e "$APP" ]; then rm -r "$APP"; fi
# ditto rather than cp -R: it preserves the signature's structure and does not
# copy the source's extended attributes along with it.
ditto "$STAGED_APP" "$APP"

echo "Verifying the BUILT bundle (not the input)…"
fail=0
check() {
    local key="$1" want="$2"
    local got
    got="$(/usr/libexec/PlistBuddy -c "Print :$key" "$APP/Contents/Info.plist" 2>/dev/null || echo "<missing>")"
    if [ "$got" = "$want" ]; then
        printf '  ok    %-28s %s\n' "$key" "$got"
    else
        printf '  FAIL  %-28s got %s, wanted %s\n' "$key" "$got" "$want"
        fail=1
    fi
}
check CFBundleIdentifier "$BUNDLE_ID"
check CFBundleName "$BUNDLE_NAME"
check CFBundleExecutable "$BUNDLE_NAME"
check CFBundlePackageType "APPL"
check CFBundleShortVersionString "$VERSION"
check LSMinimumSystemVersion "$MIN_MACOS"
check LSUIElement "true"
check CFBundleIconFile "$ICON_NAME"
check NSAppleEventsUsageDescription "Premove asks Finder which folder each window shows, so a restore can reopen Finder windows on the right folders."

# An Info.plist key naming an icon that is not there renders as a blank page,
# and the plist check alone would call that fine.
if [ -s "$APP/Contents/Resources/$ICON_NAME.icns" ]; then
    printf '  ok    %-28s %s\n' "Resources/$ICON_NAME.icns" \
        "$(sips -g pixelHeight "$APP/Contents/Resources/$ICON_NAME.icns" 2>/dev/null \
            | sed -n 's/.*pixelHeight: //p' | head -1)px"
else
    printf '  FAIL  %-28s missing or empty\n' "Resources/$ICON_NAME.icns"; fail=1
fi

if [ -x "$APP/Contents/MacOS/$BUNDLE_NAME" ]; then
    printf '  ok    %-28s present and executable\n' "MacOS/$BUNDLE_NAME"
else
    printf '  FAIL  %-28s missing or not executable\n' "MacOS/$BUNDLE_NAME"; fail=1
fi

if codesign --verify --deep --strict "$APP" 2>/dev/null; then
    printf '  ok    %-28s %s\n' "codesign" "$(codesign -dv "$APP" 2>&1 | grep -m1 Signature || echo signed)"
else
    printf '  FAIL  %-28s signature does not verify\n' "codesign"; fail=1
fi
# Read the team back OUT of the bundle. "signed" is not the claim that matters;
# a STABLE identity is, and ad-hoc silently is not one.
TEAM="$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
if [ -n "$TEAM" ] && [ "$TEAM" != "not set" ]; then
    printf '  ok    %-28s %s (grant survives rebuilds)\n' "TeamIdentifier" "$TEAM"
else
    printf '  note  %-28s none (ad-hoc): Accessibility must be given again after a rebuild\n' "TeamIdentifier"
fi

[ "$fail" -eq 0 ] || { echo "Bundle verification FAILED" >&2; exit 1; }
echo
echo "Built $APP"
