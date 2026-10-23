#!/bin/bash
# Builds ExplainOnVideo and creates a locally signed build/ExplainOnVideo.app.
set -euo pipefail
cd "$(dirname "$0")"
# SELFTEST=1 compiles the hidden --autoprueba/--autoprueba-ui test modes (local use only).
SWIFT_FLAGS=()
if [ "${SELFTEST:-}" = "1" ]; then
  SWIFT_FLAGS=(-Xswiftc -DSELFTEST)
  MODE="SELFTEST (self-test flags compiled in; do not distribute)"
else
  MODE="release (no self-tests)"
fi
swift build -c release ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"}
APP="build/ExplainOnVideo.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Copy to a temporary file and rename it into place. Overwriting the executable in
# place would invalidate the code signature of a copy that is already running, and
# macOS would kill it. A rename gives the new binary its own file instead.
BIN="$APP/Contents/MacOS/ExplainOnVideo"
cp -f "$(swift build -c release ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"} --show-bin-path)/ExplainOnVideo" "$BIN.new"
mv -f "$BIN.new" "$BIN"
cp -f Resources/Info.plist "$APP/Contents/Info.plist"

# App icon: draw the 1024 px master, derive every size, and pack AppIcon.icns.
ICON_DIR=".build/AppIcon.iconset"
mkdir -p "$ICON_DIR"
swift Resources/Icon/make_icon.swift Resources/Icon/icon_1024.png
for size in 16 32 128 256 512; do
  sips -z $size $size Resources/Icon/icon_1024.png --out "$ICON_DIR/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z $double $double Resources/Icon/icon_1024.png --out "$ICON_DIR/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICON_DIR" -o "$APP/Contents/Resources/AppIcon.icns"
# Signing with a stable certificate keeps macOS from invalidating permissions
# (screen, camera, microphone) on every rebuild. Without a certificate: ad-hoc.
# Hardened runtime + entitlements: camera and microphone must be declared;
# screen capture needs no entitlement.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"
codesign --force --options runtime --entitlements Resources/ExplainOnVideo.entitlements --sign "${IDENTITY:--}" "$APP"
echo "Signed with: ${IDENTITY:-ad-hoc}"
echo "Build mode: $MODE"
echo "Done: $(pwd)/$APP"
