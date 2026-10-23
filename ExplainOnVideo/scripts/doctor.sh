#!/bin/bash
# Checks everything needed to build, install and test ExplainOnVideo.
#   ./scripts/doctor.sh          report only
#   ./scripts/doctor.sh --fix    also request what can be requested automatically
set -uo pipefail
cd "$(dirname "$0")/.."

FIX=0
[ "${1:-}" = "--fix" ] && FIX=1

APP_NAME="ExplainOnVideo"
BUILD_APP="build/$APP_NAME.app"
INSTALLED="${PREFIX:-$HOME/Applications}/$APP_NAME.app"
FAILS=0
WARNS=0

ok()   { printf '  \033[32m✔\033[0m %s\n' "$1"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$1"; WARNS=$((WARNS + 1)); }
fail() { printf '  \033[31m✘\033[0m %s\n' "$1"; FAILS=$((FAILS + 1)); }
hint() { printf '      → %s\n' "$1"; }
section() { printf '\n\033[1m%s\033[0m\n' "$1"; }

section "System"
MACOS=$(sw_vers -productVersion)
if [ "${MACOS%%.*}" -ge 15 ]; then ok "macOS $MACOS"; else fail "macOS $MACOS (needs 15 or later)"; fi

SWIFT_LINE=$(swift --version 2>/dev/null | grep -o 'Swift version [0-9.]*' | head -1)
SWIFT_MAJOR=$(echo "$SWIFT_LINE" | grep -o '[0-9]*' | head -1)
if [ -n "$SWIFT_MAJOR" ] && [ "$SWIFT_MAJOR" -ge 6 ]; then
  ok "$SWIFT_LINE"
else
  fail "Swift 6 or later not found (${SWIFT_LINE:-none})"
  hint "Install Xcode 16+ and run: sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer"
fi

IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')
if [ -n "$IDENTITY" ]; then
  ok "Signing identity: $IDENTITY"
else
  warn "No Apple Development certificate: builds are signed ad-hoc"
  hint "macOS will ask for permissions again after every rebuild. See README › Code signing."
fi

check_bundle() {
  local label="$1" app="$2"
  if [ ! -d "$app" ]; then
    warn "$label not found at $app"
    return 1
  fi
  if codesign --verify --strict "$app" 2>/dev/null; then ok "$label signature valid"; else fail "$label signature invalid"; fi
  # Capture first: `grep -q` under pipefail can report a false failure (SIGPIPE).
  local info symbols
  info=$(codesign -dv "$app" 2>&1)
  if [[ "$info" == *"(runtime)"* ]]; then ok "$label hardened runtime on"; else fail "$label hardened runtime off"; fi
  local ents
  ents=$(codesign -d --entitlements :- "$app" 2>/dev/null)
  if echo "$ents" | grep -q device.camera && echo "$ents" | grep -q device.audio-input; then
    ok "$label camera and microphone entitlements present"
  else
    fail "$label missing camera/microphone entitlements"
  fi
  symbols=$(nm "$app/Contents/MacOS/$APP_NAME" 2>/dev/null)
  if [[ "$symbols" == *runUITest* || "$symbols" == *runSelfTest* ]]; then
    warn "$label is a self-test build (do not install or share it)"
    hint "Run: make"
  fi
  return 0
}

section "Build"
check_bundle "Build" "$BUILD_APP" || hint "Run: make"

section "Installed app"
if check_bundle "Installed app" "$INSTALLED"; then
  B=$(codesign -dvvv "$BUILD_APP" 2>&1 | awk -F= '/^CDHash=/ {print $2}')
  I=$(codesign -dvvv "$INSTALLED" 2>&1 | awk -F= '/^CDHash=/ {print $2}')
  if [ -n "$B" ] && [ "$B" = "$I" ]; then ok "Installed copy matches the latest build"
  elif [ -n "$B" ]; then warn "Installed copy is older than the latest build"; hint "Run: make install"; fi
else
  hint "Run: make install"
fi

section "App permissions (Camera, Microphone, Screen Recording)"
echo "  macOS only lets the app itself read its permissions."
echo "  ExplainOnVideo opens its permission check on first launch when anything is missing,"
echo "  and any time from Help › Check Permissions…"
if [ "$FIX" = 1 ] && [ -d "$INSTALLED" ]; then
  open "$INSTALLED"
  hint "Opened the app so it can check its permissions."
fi

section "Terminal Accessibility (optional, only for automated UI tests)"
TERMINAL_APP="${TERM_PROGRAM:-your terminal}"
case "$TERMINAL_APP" in iTerm.app) TERMINAL_APP="iTerm" ;; Apple_Terminal) TERMINAL_APP="Terminal" ;; esac
if osascript -e 'tell application "System Events" to get name of every UI element of process "Dock"' >/dev/null 2>&1; then
  ok "$TERMINAL_APP can control other apps (UI tests can click)"
else
  warn "$TERMINAL_APP does not have Accessibility access (UI tests cannot click)"
  if [ "$FIX" = 1 ]; then
    # Only open the page: a request made from a helper process (swift, python...) would be
    # attributed to that helper, not to the terminal, and would add the wrong entry.
    open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    hint "Opened System Settings › Privacy & Security › Accessibility."
    hint "Turn on $TERMINAL_APP. If it is not listed, click + and add it from Applications."
    hint "Then fully quit $TERMINAL_APP (⌘Q) and reopen it; the access applies only after a restart."
  else
    hint "Run: make doctor-fix   (or turn on $TERMINAL_APP in Privacy & Security › Accessibility)"
  fi
fi

printf '\n'
if [ "$FAILS" -gt 0 ]; then
  printf '\033[31m%d problem(s)\033[0m, %d warning(s)\n' "$FAILS" "$WARNS"; exit 1
elif [ "$WARNS" -gt 0 ]; then
  printf '\033[33mNo problems\033[0m, %d warning(s)\n' "$WARNS"
else
  printf '\033[32mAll checks passed\033[0m\n'
fi
