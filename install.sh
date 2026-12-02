#!/bin/bash
# Work Tracker installer (macOS). Safe to run again: your settings and history are kept.
set -e
ROOT="$(cd "$(dirname "$0")" && pwd)"
DIR="$HOME/.worktracker"
APP="$HOME/Applications/Work Tracker.app"
LABEL="com.worktracker.agent"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
TEST="${WT_TEST:-}"        # WT_TEST=1: only copy files, touch nothing else (used by the tests)

echo "-> Installing Work Tracker"
mkdir -p "$DIR/log" "$DIR/cache" "$DIR/icons" "$DIR/app"

# stop an older copy first
if [ -z "$TEST" ]; then
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  pkill -x WorkTracker 2>/dev/null || true
fi

cp "$ROOT/src/tracker.sh" "$ROOT/src/build.sh" "$ROOT/src/index.html" "$ROOT/uninstall.sh" "$DIR/"
cp "$ROOT/assets/icon.png" "$DIR/icon.png"
chmod +x "$DIR/tracker.sh" "$DIR/build.sh" "$DIR/uninstall.sh"
[ -f "$DIR/apps.conf" ] || printf 'Premiere|Premiere|p0\nAfter Effects|After Effects|p1\n' > "$DIR/apps.conf"
rm -f "$DIR/cache/"*.tsv 2>/dev/null || true

# ---- the app: ~/Applications/Work Tracker.app ----
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/src/Info.plist" "$APP/Contents/Info.plist"

if [ -z "$TEST" ] && command -v sips >/dev/null && command -v iconutil >/dev/null; then
  SET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$SET"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$ROOT/assets/icon.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$ROOT/assets/icon.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns" || true
fi

# native window (WKWebView) if the compiler is there, otherwise a Chrome app window
BUILT=""
if [ -z "$TEST" ] && xcode-select -p >/dev/null 2>&1 && xcrun --find swiftc >/dev/null 2>&1; then
  TMP="$(mktemp -d)"
  cp "$ROOT/src/WorkTracker.swift" "$TMP/main.swift"
  if swiftc -O "$TMP/main.swift" -o "$APP/Contents/MacOS/WorkTracker" >"$DIR/app/build.log" 2>&1; then
    BUILT=1
  fi
  rm -rf "$TMP"
fi
if [ -z "$BUILT" ]; then
  cp "$ROOT/src/open-in-chrome.sh" "$APP/Contents/MacOS/WorkTracker"
  chmod +x "$APP/Contents/MacOS/WorkTracker"
  [ -z "$TEST" ] && echo "Note: could not build the native window (install Xcode Command Line Tools: xcode-select --install, then run this again). Using a Chrome app window; the \"+\" button needs the native window."
fi

if [ -n "$TEST" ]; then echo "Done (test mode)."; exit 0; fi

codesign --force --deep -s - "$APP" >/dev/null 2>&1 || true
xattr -cr "$APP" 2>/dev/null || true

# ---- autostart: a LaunchAgent that keeps the tracker running and starts it at every login ----
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$DIR/tracker.sh</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>$DIR/agent.out</string>
  <key>StandardErrorPath</key><string>$DIR/agent.err</string>
</dict>
</plist>
PL
if ! launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null; then
  launchctl load -w "$PLIST" 2>/dev/null || true
fi
launchctl kickstart -k "gui/$(id -u)/$LABEL" 2>/dev/null || true

killall Dock 2>/dev/null || true     # makes the new Dock/Spotlight icon appear right away
sleep 1
open "$APP"
echo ""
echo "Done. The tracker now starts by itself at every login. Open it any time: Spotlight -> Work Tracker."
