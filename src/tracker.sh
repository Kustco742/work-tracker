#!/bin/bash
# Work Tracker background agent. Every 5 seconds it appends one line to ~/.worktracker/log/<day>.log:
#   <unix time> <seconds since last keyboard/mouse input> <name of the frontmost app>
# If you track websites and a browser is in front, the line gets one more field: a TAB and the tracked
# domain (e.g. "@youtube.com"). Only domains you added yourself are ever written; every other page
# is dropped on the spot. Never recorded: window titles, full URLs, keystrokes, screenshots.
DIR="$HOME/.worktracker"
LOGDIR="$DIR/log"
PERM="$DIR/site-perm"
mkdir -p "$LOGDIR" "$DIR/cache"
shopt -s nocasematch

SITES=""
sites_refresh() {
  # tracked domains = match names starting with "@" in apps.conf
  SITES=$(awk -F'|' '{ n = split($2, a, "~"); for (i = 1; i <= n; i++) { x = a[i]; gsub(/^[ \t]+|[ \t]+$/, "", x); if (substr(x, 1, 1) == "@") printf "%s ", substr(x, 2) } }' "$DIR/apps.conf" 2>/dev/null)
}

# URL of the active tab of the browser that is in front ("" if there is none or it is a private window)
browser_url() {
  case "$1" in
    Safari)
      osascript <<EOF 2>&1
with timeout of 2 seconds
tell application "Safari"
  if (count of windows) is 0 then return ""
  return URL of current tab of front window
end tell
end timeout
EOF
      ;;
    "Google Chrome"*|Chromium|"Brave Browser"*|"Microsoft Edge"*|Vivaldi|Opera|Arc)
      osascript <<EOF 2>&1
with timeout of 2 seconds
tell application "$1"
  if (count of windows) is 0 then return ""
  try
    if (mode of front window) is "incognito" then return ""
  end try
  return URL of active tab of front window
end tell
end timeout
EOF
      ;;
  esac
}

n=0
while true; do
  now=$(date +%s)
  day=$(date +%F)
  app=""
  asn=$(lsappinfo front 2>/dev/null)
  if [ -n "$asn" ]; then
    app=$(lsappinfo info -only name "$asn" 2>/dev/null | sed -n 's/.*="\(.*\)"$/\1/p')
  fi
  [ -z "$app" ] && app="?"
  idle=$(ioreg -c IOHIDSystem 2>/dev/null | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}')
  [ -z "$idle" ] && idle=0

  if [ $((n % 6)) -eq 0 ]; then sites_refresh; fi

  site=""
  if [ -n "$SITES" ]; then
    case "$app" in
      Safari|"Google Chrome"*|Chromium|"Brave Browser"*|"Microsoft Edge"*|Vivaldi|Opera|Arc)
        out=$(browser_url "$app")
        case "$out" in
          *-1743*)
            # macOS has not allowed us to talk to this browser yet: remember it so the app can say so
            printf '%s\n' "$app" > "$PERM"
            ;;
          http://*|https://*)
            [ -e "$PERM" ] && rm -f "$PERM"
            host=${out#*://}
            host=${host%%[/:?#]*}
            host=${host#www.}
            for d in $SITES; do
              if [[ $host == "$d" || $host == *."$d" ]]; then site="$d"; break; fi
            done
            ;;
        esac
        ;;
    esac
  fi

  if [ -n "$site" ]; then
    printf '%s %s %s\t@%s\n' "$now" "$idle" "$app" "$site" >> "$LOGDIR/$day.log"
  else
    printf '%s %s %s\n' "$now" "$idle" "$app" >> "$LOGDIR/$day.log"
  fi

  n=$((n + 1))
  if [ $((n % 6)) -eq 1 ]; then
    "$DIR/build.sh" >/dev/null 2>&1 &
  fi
  sleep 5
done
