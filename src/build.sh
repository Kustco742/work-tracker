#!/bin/bash
# Work Tracker: turns the raw foreground-app logs into work sessions and writes data.js for the page.
# Usage: build.sh [--wait]   (--wait: wait for a build that is already running instead of skipping)
#
# apps.conf, one tracked app per line:   label|match|color|icon
#   label  what you see in the UI (rename it freely, history is kept)
#   match  how the app is recognised: names separated by "~"  (e.g. "After Effects~AE")
#          names are normalised (lowercase, no years/versions/"beta"), so
#          "Adobe After Effects 2025" and "... 2026 (Beta)" are the same app
#          a name starting with "@" is a website (e.g. "@youtube.com"): time in a browser tab on that domain
#   color  p0..p4 (built-in palette) or #rrggbb; empty = automatic (used on the charts)
#   icon   icons/<name>.png saved by the native shell (the app's or site's own icon); empty = colored dot

DIR="${WT_DIR:-$HOME/.worktracker}"
LOGDIR="$DIR/log"
CACHE="$DIR/cache"
CONF="$DIR/apps.conf"
THR=180   # seconds without keyboard/mouse inside a tracked app = idle
GAP=600   # pause in OTHER apps (reference video, chat...) that still counts as part of the work

mkdir -p "$CACHE" "$LOGDIR"
[ -f "$CONF" ] || printf 'Premiere|Premiere|p0\nAfter Effects|After Effects|p1\n' > "$CONF"

LOCK="$DIR/.build.lock"
tries=0
until mkdir "$LOCK" 2>/dev/null; do
  if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +2 2>/dev/null)" ]; then
    rmdir "$LOCK" 2>/dev/null
    continue
  fi
  if [ "$1" = "--wait" ] && [ "$tries" -lt 20 ]; then
    tries=$((tries + 1))
    sleep 0.5
  else
    exit 0
  fi
done
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

today=$(date +%F)

AWK_COMMON='
function norm(s,   t) {
  t = tolower(s)
  gsub(/\([^)]*\)/, " ", t)
  gsub(/beta|prerelease|pre-release/, " ", t)
  gsub(/[0-9]+([._-][0-9]+)*/, " ", t)
  gsub(/[ \t]+/, " ", t)
  sub(/^ /, "", t); sub(/ $/, "", t)
  return t
}
function jesc(s) { gsub(/\\/, "", s); gsub(/"/, "", s); return s }
# websites ("@domain") are only lowercased, everything else is normalised
function nid(s) { return (substr(s, 1, 1) == "@") ? tolower(s) : norm(s) }
'

# One day of log -> sessions. A session = work in a tracked app (in front + input within THR seconds).
# Time in other apps between such moments counts if the pause is at most GAP seconds.
# Idle time inside the tracked app and sleep never count.
AWK_DAY='
BEGIN {
  na = 0
  while ((getline line < conf) > 0) {
    if (line ~ /^[ \t]*(#|$)/) continue
    n = split(line, P, "|")
    label = P[1]
    m = (n >= 2 && P[2] != "") ? P[2] : label
    if (label == "") continue
    na++
    nalt[na] = 0
    k = split(m, Q, "~")
    for (j = 1; j <= k; j++) {
      a = nid(Q[j])
      if (a != "" && a != "@") { nalt[na]++; alt[na, nalt[na]] = a }
    }
    id[na] = alt[na, 1]
    if (nalt[na] == 0) na--
  }
  close(conf)
  prev = 0; cur = 0; csec = 0; pend = 0
}
function flush() {
  if (cur && csec >= 60) printf "%s\t%s\t%d\t%d\t%d\n", day, id[cur], st, en, csec
  cur = 0; csec = 0; pend = 0
}
{
  ts = $1 + 0; idle = $2 + 0
  app = $0
  sub(/^[0-9]+ [0-9]+ /, "", app)
  site = ""
  p = index(app, "\t")
  if (p) { site = tolower(substr(app, p + 1)); app = substr(app, 1, p - 1) }
  w = ts - prev; if (w <= 0 || w > 10) w = 5
  pt = prev; prev = ts
  if (app == "loginwindow" || app == "ScreenSaverEngine") next
  if (!(app in NC)) NC[app] = norm(app)
  an = NC[app]
  hit = 0
  for (i = 1; i <= na && !hit; i++)
    for (j = 1; j <= nalt[i]; j++) {
      x = alt[i, j]
      if (substr(x, 1, 1) == "@") { if (x == site) { hit = i; break } }
      else if (index(an, x) > 0) { hit = i; break }
    }
  if (cur && ts - en > gap) flush()
  if (hit) {
    if (idle > thr) { pend = 0; next }
    if (cur && cur != hit) { csec += pend; if (pt > en) en = pt; flush() }
    if (!cur) { cur = hit; st = ts; csec = 0; pend = 0 }
    csec += pend + w; pend = 0; en = ts
  } else if (cur) {
    pend += w
  }
}
END { flush() }
'

AWK_APPS='
BEGIN { FS = "|"; first = 1 }
/^[ \t]*(#|$)/ { next }
{
  label = $1
  m = (NF >= 2 && $2 != "") ? $2 : label
  c = $3
  ic = $4
  if (label == "") next
  alt = m; sub(/~.*/, "", alt)
  sub(/^[ \t]+/, "", alt)
  if (!first) printf ","
  first = 0
  printf "{\"id\":\"%s\",\"label\":\"%s\",\"match\":\"%s\",\"color\":\"%s\",\"icon\":\"%s\"}", jesc(nid(alt)), jesc(label), jesc(m), jesc(c), jesc(ic)
}
'

AWK_SESS='
BEGIN { f = 1 }
{
  if (!f) printf ","
  f = 0
  printf "[\"%s\",\"%s\",%s,%s,%s]", $1, jesc($2), $3, $4, $5
}
'

build_day() {
  d="$1"
  if [ -f "$LOGDIR/$d.log" ]; then
    src=(cat "$LOGDIR/$d.log")
  elif [ -f "$LOGDIR/$d.log.gz" ]; then
    src=(gzip -dc "$LOGDIR/$d.log.gz")
  else
    return
  fi
  "${src[@]}" | awk -v day="$d" -v thr="$THR" -v gap="$GAP" -v conf="$CONF" "${AWK_COMMON}${AWK_DAY}" \
    > "$CACHE/$d.tsv.tmp" && mv "$CACHE/$d.tsv.tmp" "$CACHE/$d.tsv"
}

for f in "$LOGDIR"/*.log "$LOGDIR"/*.log.gz; do
  [ -e "$f" ] || continue
  b=$(basename "$f")
  d="${b%%.log*}"
  if [ "$d" = "$today" ] || [ ! -f "$CACHE/$d.tsv" ] || [ "$CONF" -nt "$CACHE/$d.tsv" ] || [ "$f" -nt "$CACHE/$d.tsv" ]; then
    build_day "$d"
  fi
done

# compress old raw logs, the session cache stays
find "$LOGDIR" -name '*.log' -mtime +7 -exec gzip -f {} \; 2>/dev/null

perm=""
[ -s "$DIR/site-perm" ] && perm=$(head -1 "$DIR/site-perm" | tr -d '"\\')
{
  printf 'window.WT={generated:%s,perm:"%s",apps:[' "$(date +%s)" "$perm"
  awk "${AWK_COMMON}${AWK_APPS}" "$CONF"
  printf '],sessions:['
  cat "$CACHE"/*.tsv 2>/dev/null | awk -F'\t' "${AWK_COMMON}${AWK_SESS}"
  printf ']};\n'
} > "$DIR/data.js.tmp" && mv "$DIR/data.js.tmp" "$DIR/data.js"
