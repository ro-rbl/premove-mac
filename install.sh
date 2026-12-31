#!/bin/bash
# Builds Premove from source and installs it.
#
#   ./install.sh                     Premove.app into ~/Applications
#   ./install.sh --to /Applications  Premove.app into another folder
#   ./install.sh --cli ~/bin         also the "premove" command, into ~/bin
#
# It needs no administrator password, installs nothing else, and does not start
# the app. PREMOVE_SIGN_IDENTITY and PREMOVE_SCRATCH_PATH are explained in
# Scripts/make-app.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$HOME/Applications"
CLI_DIR=""

usage() { echo "usage: ./install.sh [--to <folder for Premove.app>] [--cli <folder for the premove command>]"; }
fail() { echo "error: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --to|--cli)
            [ $# -ge 2 ] && [ -n "$2" ] || { usage >&2; exit 64; }
            if [ "$1" = "--to" ]; then APP_DIR="$2"; else CLI_DIR="$2"; fi
            shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 64 ;;
    esac
done

# What the build needs, checked first so that a missing piece has a clear answer.
[ "$(uname -s)" = "Darwin" ] || fail "Premove is a macOS app; this is $(uname -s)."
MACOS="$(sw_vers -productVersion)"
[ "${MACOS%%.*}" -ge 14 ] || fail "Premove needs macOS 14 or later; this Mac has $MACOS."
# Asked before swift is called: without developer tools, calling swift opens a
# system dialog instead of printing anything useful.
xcode-select -p >/dev/null 2>&1 \
    || fail "Apple's developer tools are missing. Install them with: xcode-select --install"
SWIFT_SAYS="$(swift --version 2>&1)" || fail "swift does not run here. It said:
$SWIFT_SAYS"
SWIFT="$(printf '%s\n' "$SWIFT_SAYS" | sed -n 's/.*Swift version \([0-9][0-9]*\).*/\1/p' | head -1)"
[ "${SWIFT:-0}" -ge 6 ] || fail "Premove needs Swift 6 or later (Xcode 16 or its Command Line Tools). This is:
$SWIFT_SAYS"

if [ -n "$CLI_DIR" ]; then
    mkdir -p "$CLI_DIR" || fail "cannot create $CLI_DIR"
    CLI_DIR="$(cd "$CLI_DIR" && pwd -P)"
    [ -w "$CLI_DIR" ] || fail "no permission to write in $CLI_DIR"
    [ ! -d "$CLI_DIR/premove" ] || fail "$CLI_DIR/premove is a folder; choose another place for the command."
fi

"$ROOT/Scripts/make-app.sh" release "$APP_DIR"
APP="$(cd "$APP_DIR" && pwd -P)/Premove.app"

if [ -n "$CLI_DIR" ]; then
    echo "Building the premove command…"
    BUILD=(swift build --package-path "$ROOT" --product premove -c release)
    if [ -n "${PREMOVE_SCRATCH_PATH:-}" ]; then BUILD+=(--scratch-path "$PREMOVE_SCRATCH_PATH"); fi
    "${BUILD[@]}" || fail "the premove command could not be built"
    # install(1) puts a new file in place, so a copy that is running is not disturbed.
    install -m 755 "$("${BUILD[@]}" --show-bin-path)/premove" "$CLI_DIR/premove"
    "$CLI_DIR/premove" --help >/dev/null || fail "$CLI_DIR/premove was installed but does not run"
    echo "Installed $CLI_DIR/premove"
fi

cat <<NEXT

Next steps
  1. Open the app:  open '$APP'
     Its icon (two overlapping windows) appears in the menu bar. There is no Dock icon.
  2. Allow it in System Settings > Privacy & Security > Accessibility. If Premove is
     not in the list, add it there with the + button.
  3. In System Settings > Desktop & Dock > Mission Control, turn off "Automatically
     rearrange Spaces based on most recent use". While it is on, Premove does not move
     windows between desktops.
  4. From the menu bar icon, choose Save New Layout…
NEXT
if [ -n "$CLI_DIR" ]; then
    case ":$PATH:" in
        *":$CLI_DIR:"*) ;;
        *) echo
           echo "$CLI_DIR is not in your PATH, so call the command as $CLI_DIR/premove or add the folder." ;;
    esac
fi
