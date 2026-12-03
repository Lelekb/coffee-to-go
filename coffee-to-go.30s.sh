#!/bin/bash
# <xbar.title>Coffee to Go</xbar.title>
# <xbar.version>1.1</xbar.version>
# <xbar.desc>Disable macOS sleep (also with the lid closed) for a set time via pmset disablesleep.</xbar.desc>
# <xbar.dependencies>bash,pmset,sudoers rule for pmset disablesleep</xbar.dependencies>
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideLastUpdated>true</swiftbar.hideLastUpdated>
# <swiftbar.hideDisablePlugin>true</swiftbar.hideDisablePlugin>
#
# SPDX-License-Identifier: GPL-3.0-or-later
# Coffee to Go: https://github.com/Lelekb/coffee-to-go
# This program is free software: you can redistribute it and/or modify it
# under the terms of the GNU General Public License as published by the Free
# Software Foundation, either version 3 of the License, or (at your option)
# any later version. It comes WITHOUT ANY WARRANTY. See the LICENSE file.
#
# Refreshes every 30 s (from the file name). When a timer runs out, the next
# refresh turns sleep back on, so it is accurate to within ~30 s. If SwiftBar
# is not running, nothing turns sleep back on (see README.md).
# Needs a sudoers rule that lets exactly these two commands run without a
# password (see README.md):
#   /usr/bin/pmset -a disablesleep 1
#   /usr/bin/pmset -a disablesleep 0

PMSET=/usr/bin/pmset
STATE_DIR="$HOME/Library/Application Support/CoffeeToGo"
# Settings and history from before the rename ("Keep Awake") move over once.
OLD_STATE_DIR="$HOME/Library/Application Support/KeepAwake"
if [ ! -e "$STATE_DIR" ] && [ -d "$OLD_STATE_DIR" ]; then
  mv "$OLD_STATE_DIR" "$STATE_DIR" 2>/dev/null
fi
UNTIL_FILE="$STATE_DIR/until"
LOCK_DIR="$STATE_DIR/lock"
NO_RULE="Couldn't change sleep: the sudoers rule for pmset is missing (see README)."

# ---- Safety limits (only while sleep is disabled) -------------------------
BATT_WARN=35          # % on battery: warn
BATT_STOP=20          # % on battery: turn sleep back on
LID_BATT_MAX_MIN=480  # lid closed on battery this long: turn sleep back on (0 = off)

# ---- Phone alerts -----------------------------------------------------------
# Picked in the menu (Settings > Phone alerts) and remembered:
#   reminders: a reminder in the "Coffee to Go" list, due now; iCloud syncs it
#              to your iPhone, which notifies you. Apple-only, no account.
#   ntfy:      ntfy.sh push (fast). Needs NTFY_TOPIC and the ntfy app.
#   off:       Mac notifications only.
ALERT_METHODS=(reminders ntfy off)
ALERT_METHOD_FILE="$STATE_DIR/alert-method"
REMINDERS_LIST="Coffee to Go"
# ntfy: a long random topic you subscribe to in the ntfy app. Anyone who
# knows the topic can read the messages, so keep it unguessable.
NTFY_TOPIC=""
# Heat uses macOS's thermal state: 0 normal, 1 fair, 2 serious, 3 critical.
# The tier is picked in the menu ("Heat protection"); critical always stops.
#   strict:   fair -> warn;            serious -> stop
#   balanced: serious, lid open -> warn; serious, lid closed -> stop  (default)
#   relaxed:  serious -> warn;          only critical stops
HEAT_TIERS=(strict balanced relaxed)
HEAT_TIER_FILE="$STATE_DIR/heat-tier"

# ---- Phone hotspot (optional) ----------------------------------------------
# With "Connect to hotspot when awake" ticked, starting keep-awake joins your
# phone's hotspot, and when sleep turns back on the Mac leaves it again (Wi-Fi
# off and on, so it rejoins your usual Wi-Fi). The hotspot must already be a
# saved network. Its name is read from "$STATE_DIR/hotspot-name" (one line),
# so it stays out of this script; HOTSPOT_NAME here overrides that file.
HOTSPOT_NAME=""
HOTSPOT_NAME_FILE="$STATE_DIR/hotspot-name"
HOTSPOT_AUTO_FILE="$STATE_DIR/hotspot-auto"     # exists = ticked
HOTSPOT_JOINED_FILE="$STATE_DIR/hotspot-joined" # we joined it: leave at the end
HOTSPOT_ROUTER=172.20.10.1                      # iPhone Personal Hotspot gateway
HOTSPOT_KEYCHAIN="Coffee to Go hotspot"        # keychain item with its password
HOTSPOT_KEYCHAIN_OLD="Keep Awake hotspot"       # name before the rename

# ---- History: every use, warning and stop, one line each -------------------
HISTORY_FILE="$STATE_DIR/history.log"
SESSION_FILE="$STATE_DIR/session-start"
HISTORY_MAX=1000   # lines kept

log_event() {
  mkdir -p "$STATE_DIR" 2>/dev/null
  printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M')" "${1//$'\n'/ }" >> "$HISTORY_FILE"
  if [ "$(wc -l < "$HISTORY_FILE")" -gt $(( HISTORY_MAX + 100 )) ]; then
    tail -n "$HISTORY_MAX" "$HISTORY_FILE" > "$HISTORY_FILE.tmp.$$" \
      && mv -f "$HISTORY_FILE.tmp.$$" "$HISTORY_FILE"
  fi
}

fmt_dur() {   # seconds -> "1h 05m" / "12m"
  local m=$(( ($1 + 59) / 60 ))
  if [ "$m" -ge 60 ]; then printf '%dh %02dm' $(( m / 60 )) $(( m % 60 ))
  else printf '%dm' "$m"; fi
}

notify() {
  /usr/bin/osascript -e "display notification \"$1\" with title \"Coffee to Go\"" >/dev/null 2>&1
  log_event "Alert: $1"
  push "$1"
}

alert_method() {
  local m
  m=$(head -c 20 "$ALERT_METHOD_FILE" 2>/dev/null | tr -d '[:space:]')
  [[ "$m" =~ ^(reminders|ntfy|off)$ ]] || m=reminders
  [ "$m" = ntfy ] && [ -z "$NTFY_TOPIC" ] && m=off
  echo "$m"
}

push() {   # to the phone; in the background so the menu never waits
  case "$(alert_method)" in
    ntfy)
      ( /usr/bin/curl -fsS -m 10 -H "Title: Coffee to Go" -H "Priority: high" \
          -H "Tags: warning" --data-binary "$1" "https://ntfy.sh/$NTFY_TOPIC" \
          >/dev/null 2>&1 & ) ;;
    reminders)
      # The message goes in as an argument, never into the script text.
      ( /usr/bin/osascript - "$REMINDERS_LIST" "Coffee to Go: $1" >/dev/null 2>&1 <<'APPLESCRIPT' &
on run argv
  set listName to item 1 of argv
  set msg to item 2 of argv
  tell application "Reminders"
    if not (exists list listName) then make new list with properties {name:listName}
    set t to (current date) + 30
    tell list listName to make new reminder with properties {name:msg, due date:t, remind me date:t}
  end tell
end run
APPLESCRIPT
      ) ;;
  esac
}

# One lock for actions and refreshes, so a refresh can't act on a stale state.
take_lock() {
  mkdir -p "$STATE_DIR" || return 1
  local i
  for i in $(seq 50); do
    if mkdir "$LOCK_DIR" 2>/dev/null; then
      trap 'rmdir "$LOCK_DIR" 2>/dev/null' EXIT
      return 0
    fi
    sleep 0.1
  done
  # Held for > 5 s: a crashed run left it behind. Take it over.
  rm -rf "$LOCK_DIR"
  mkdir "$LOCK_DIR" 2>/dev/null || return 1
  trap 'rmdir "$LOCK_DIR" 2>/dev/null' EXIT
}

# Prints 0 or 1; fails if the state can't be read.
read_state() {
  local out v
  out=$("$PMSET" -g 2>/dev/null) || return 1
  v=$(awk '/SleepDisabled/ {print $2; exit}' <<<"$out")
  [[ "$v" =~ ^[01]$ ]] || return 1
  echo "$v"
}

# Set disablesleep and confirm it took effect (pmset can exit 0 on failure).
set_state() {
  /usr/bin/sudo -n "$PMSET" -a disablesleep "$1" >/dev/null 2>&1 || return 1
  [ "$(read_state)" = "$1" ]
}

read_until() {
  local u=""
  [ -f "$UNTIL_FILE" ] && u=$(head -c 20 "$UNTIL_FILE")
  [[ "$u" =~ ^[0-9]{1,12}$ ]] && echo "$u"
}

write_until() {   # atomic: write a temp file, then rename
  local tmp="$UNTIL_FILE.tmp.$$"
  echo "$1" > "$tmp" && mv -f "$tmp" "$UNTIL_FILE"
}

hotspot_name() {
  if [ -n "$HOTSPOT_NAME" ]; then echo "$HOTSPOT_NAME"; return; fi
  head -n 1 "$HOTSPOT_NAME_FILE" 2>/dev/null | head -c 64
}

wifi_dev() {
  /usr/sbin/networksetup -listallhardwareports 2>/dev/null \
    | awk '/Hardware Port: Wi-Fi/ {getline; print $2; exit}'
}

on_hotspot() {   # macOS hides Wi-Fi names, so go by the hotspot's gateway
  local dev
  dev=$(wifi_dev) || return 1
  [ "$(/usr/sbin/ipconfig getoption "$dev" router 2>/dev/null)" = "$HOTSPOT_ROUTER" ]
}

# Join the hotspot in the background (it takes a few seconds).
join_hotspot() {
  local name dev
  [ -f "$HOTSPOT_AUTO_FILE" ] || return 0
  name=$(hotspot_name); dev=$(wifi_dev)
  [ -n "$name" ] && [ -n "$dev" ] || return 0
  on_hotspot && return 0   # already on it: leave it alone at the end too
  : > "$HOTSPOT_JOINED_FILE"
  log_event "Joining hotspot"
  (
    /usr/sbin/networksetup -setairportpower "$dev" on >/dev/null 2>&1
    # macOS won't join from a script without the password; it comes from
    # your login keychain (see README), never from this file.
    pw=$(/usr/bin/security find-generic-password -s "$HOTSPOT_KEYCHAIN" \
           -a "$name" -w 2>/dev/null) \
      || pw=$(/usr/bin/security find-generic-password -s "$HOTSPOT_KEYCHAIN_OLD" \
           -a "$name" -w 2>/dev/null)
    /usr/sbin/networksetup -setairportnetwork "$dev" "$name" ${pw:+"$pw"} >/dev/null 2>&1
    pw=""
    for i in 1 2 3 4 5 6 7 8 9 10; do on_hotspot && exit 0; sleep 2; done
    notify "Couldn't join the hotspot \"$name\". Is Personal Hotspot on, and the phone nearby?"
  ) </dev/null >/dev/null 2>&1 &
}

# Leave the hotspot we joined: Wi-Fi off and on, macOS rejoins the best network.
leave_hotspot() {
  local dev
  [ -f "$HOTSPOT_JOINED_FILE" ] || return 0
  rm -f "$HOTSPOT_JOINED_FILE"
  on_hotspot || return 0   # already on another network
  dev=$(wifi_dev) || return 0
  log_event "Leaving hotspot (Wi-Fi off and on)"
  /usr/sbin/networksetup -setairportpower "$dev" off >/dev/null 2>&1
  sleep 1
  /usr/sbin/networksetup -setairportpower "$dev" on >/dev/null 2>&1
}

# ---- Lid watcher: closing the lid turns the screen off (and so locks it) ---
# With sleep disabled, closing the lid no longer sleeps the Mac, so macOS
# doesn't lock it either. A small background loop puts the display to sleep
# when the lid closes; with "Require password: immediately" that locks it.
# It runs only while sleep is disabled and exits on its own afterwards.
WATCH_PID_FILE="$STATE_DIR/lid-watcher.pid"
# Both on by default; a file here means that one is turned off.
LID_NOLOCK_FILE="$STATE_DIR/lid-no-lock"
LID_NOSCREEN_FILE="$STATE_DIR/lid-no-screen-off"

lid_is_closed() {
  /usr/sbin/ioreg -r -k AppleClamshellState -d 1 2>/dev/null \
    | grep -q '"AppleClamshellState" = Yes'
}

# Turning the display off alone doesn't lock (macOS allows a short grace
# period), so lock explicitly via the system's lock call, as Control-Cmd-Q
# does. Uses the developer tools' python3 only if present, so macOS never
# pops an "install developer tools" dialog.
lock_screen() {
  local py
  for py in /Library/Developer/CommandLineTools/usr/bin/python3 \
            "$(/usr/bin/xcode-select -p 2>/dev/null)/usr/bin/python3"; do
    [ -x "$py" ] || continue
    "$py" -I -c 'import ctypes; ctypes.CDLL("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login").SACLockScreenImmediate()' \
      >/dev/null 2>&1 && return 0
  done
  return 1
}

watcher_running() {
  local pid
  pid=$(head -c 10 "$WATCH_PID_FILE" 2>/dev/null)
  [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null \
    && ps -p "$pid" -o command= 2>/dev/null | grep -q "$(basename "$0") lidwatch"
}

start_watcher() {
  watcher_running && return 0
  nohup "$0" lidwatch </dev/null >/dev/null 2>&1 &
  disown 2>/dev/null
  return 0
}

# ---- Menu actions --------------------------------------------------------
case "$1" in
  on|add)   # on [secs]: start / replace the timer · add secs: extend it
    secs="$2"
    if [ -n "$secs" ] && ! [[ "$secs" =~ ^[0-9]{1,6}$ ]]; then exit 1; fi
    [ "$1" = add ] && [ -z "$secs" ] && exit 1
    take_lock || exit 1
    now=$(date +%s) || exit 1
    old=$(read_until)
    base=$now
    if [ "$1" = add ] && [ -n "$old" ] && [ "$old" -gt "$now" ]; then base=$old; fi
    # Save the deadline first, so sleep is never disabled without one.
    if [ -n "$secs" ]; then
      write_until $(( base + 10#$secs )) || exit 1
    else
      rm -f "$UNTIL_FILE"   # no end time: stays on until turned off
    fi
    if ! set_state 1; then
      if [ -n "$old" ]; then write_until "$old"; else rm -f "$UNTIL_FILE"; fi
      notify "$NO_RULE"
    else
      [ -f "$SESSION_FILE" ] || echo "$now" > "$SESSION_FILE"
      if [ -z "$secs" ]; then log_event "Kept awake until you stop"
      elif [ "$1" = add ]; then log_event "Added $(fmt_dur "$secs") (until $(date -r $(( base + 10#$secs )) +%H:%M))"
      else log_event "Kept awake for $(fmt_dur "$secs") (until $(date -r $(( now + 10#$secs )) +%H:%M))"; fi
      start_watcher
      join_hotspot
    fi
    exit 0
    ;;
  lidwatch)   # background loop, started by start_watcher
    mkdir -p "$STATE_DIR" || exit 1
    watcher_running && exit 0
    echo $$ > "$WATCH_PID_FILE"
    trap 'rm -f "$WATCH_PID_FILE"' EXIT
    was_closed=0; lid_is_closed && was_closed=1
    n=0
    while :; do
      if lid_is_closed; then
        if [ "$was_closed" = 0 ]; then
          did=""
          if [ ! -f "$LID_NOLOCK_FILE" ]; then
            lock_screen && did="screen locked"
          fi
          if [ ! -f "$LID_NOSCREEN_FILE" ]; then
            /usr/bin/pmset displaysleepnow >/dev/null 2>&1
            did="${did:+$did, }screen off"
          fi
          [ -n "$did" ] && log_event "Lid closed: $did"
        fi
        was_closed=1
      else
        was_closed=0
      fi
      # Every ~20 s: stop once sleep is back to normal.
      if [ $(( n++ % 10 )) -eq 0 ] && [ "$(read_state)" != 1 ]; then exit 0; fi
      sleep 2
    done
    ;;
  lidopt)    # tick / untick "When the lid closes" options
    case "$2" in
      lock)   f="$LID_NOLOCK_FILE";   what="lock the screen" ;;
      screen) f="$LID_NOSCREEN_FILE"; what="turn the screen off" ;;
      *) exit 1 ;;
    esac
    take_lock || exit 1
    if [ -f "$f" ]; then rm -f "$f"; log_event "Lid close will $what"
    else : > "$f"; log_event "Lid close won't $what"; fi
    exit 0
    ;;
  hotspot)   # tick / untick "Connect to hotspot when awake"
    take_lock || exit 1
    if [ -f "$HOTSPOT_AUTO_FILE" ]; then
      rm -f "$HOTSPOT_AUTO_FILE"
    else
      : > "$HOTSPOT_AUTO_FILE"
      [ "$(read_state)" = 1 ] && join_hotspot
    fi
    exit 0
    ;;
  testpush)
    push "Test: phone alerts from Coffee to Go work."
    exit 0
    ;;
  alerts)
    [[ "$2" =~ ^(reminders|ntfy|off)$ ]] || exit 1
    take_lock || exit 1
    echo "$2" > "$ALERT_METHOD_FILE"
    exit 0
    ;;
  icon)
    [[ "$2" =~ ^[a-z]{1,10}$ ]] || exit 1
    take_lock || exit 1
    echo "$2" > "$STATE_DIR/icon"
    exit 0
    ;;
  heat)
    [[ "$2" =~ ^(strict|balanced|relaxed)$ ]] || exit 1
    take_lock || exit 1
    echo "$2" > "$HEAT_TIER_FILE"
    log_event "Heat protection set to $2"
    exit 0
    ;;
  off)
    take_lock || exit 1
    if set_state 0; then
      rm -f "$UNTIL_FILE"
      log_event "Stopped by you"
    else
      notify "$NO_RULE"
    fi
    exit 0
    ;;
esac

# ---- Refresh: read state, enforce the timer --------------------------------
take_lock
problem=""
now=$(date +%s)
until=$(read_until)

if ! disabled=$(read_state); then
  disabled="?"
  problem="Couldn't read the sleep setting"
fi

if [ "$disabled" = "1" ] && [ -n "$until" ] && [ "$now" -ge "$until" ]; then
  if set_state 0; then
    rm -f "$UNTIL_FILE"
    disabled=0
    until=""
    log_event "Timer ended"
  else
    problem="Time is up, but sleep couldn't be turned back on"
  fi
fi

[ "$disabled" = "1" ] && start_watcher

# ---- Safety: battery, lid, heat --------------------------------------------
# KA_TEST_* variables exist only for testing; SwiftBar never sets them.
batt_info=$(/usr/bin/pmset -g batt 2>/dev/null)
on_battery=0
grep -q "'Battery Power'" <<<"$batt_info" && on_battery=1
batt=$(grep -Eo '[0-9]+%' <<<"$batt_info" | head -1 | tr -d %)
lid_closed=0
/usr/sbin/ioreg -r -k AppleClamshellState -d 1 2>/dev/null \
  | grep -q '"AppleClamshellState" = Yes' && lid_closed=1
therm=$(/usr/bin/osascript -l JavaScript \
  -e 'ObjC.import("Foundation"); $.NSProcessInfo.processInfo.thermalState' 2>/dev/null)
on_battery=${KA_TEST_ON_BATTERY:-$on_battery}
batt=${KA_TEST_BATT:-$batt}
lid_closed=${KA_TEST_LID_CLOSED:-$lid_closed}
therm=${KA_TEST_THERM:-$therm}
[[ "$batt" =~ ^[0-9]+$ ]] || batt=""
[[ "$therm" =~ ^[0-3]$ ]] || therm=""
heat_tier=$(head -c 20 "$HEAT_TIER_FILE" 2>/dev/null | tr -d '[:space:]')
[[ "$heat_tier" =~ ^(strict|balanced|relaxed)$ ]] || heat_tier=balanced
THERM_NAMES=(normal fair serious critical)

LIDBATT_FILE="$STATE_DIR/lid-on-battery-since"
warnings=()
stop_reason=""

notify_once() {   # one notification per keep-awake session per key
  local f="$STATE_DIR/warned-$1"
  [ -f "$f" ] && return
  : > "$f"
  notify "$2"
}

if [ "$disabled" = "1" ]; then
  # Battery
  if [ "$on_battery" = "1" ] && [ -n "$batt" ]; then
    if [ "$batt" -le "$BATT_STOP" ]; then
      stop_reason="battery is at ${batt}%"
    elif [ "$batt" -le "$BATT_WARN" ]; then
      warnings+=("Battery low: ${batt}% (sleep comes back at ${BATT_STOP}%)")
      notify_once batt "Battery at ${batt}%. Sleep turns back on at ${BATT_STOP}%."
    fi
  fi

  # Lid closed on battery (in a bag) is normal use: no warning.
  # Optional time cap when LID_BATT_MAX_MIN > 0.
  if [ "$LID_BATT_MAX_MIN" -gt 0 ] && [ "$lid_closed" = "1" ] && [ "$on_battery" = "1" ]; then
    [[ "$(head -c 20 "$LIDBATT_FILE" 2>/dev/null)" =~ ^[0-9]+$ ]] || echo "$now" > "$LIDBATT_FILE"
    since=$(head -c 20 "$LIDBATT_FILE")
    mins=$(( (now - since) / 60 ))
    if [ "$mins" -ge "$LID_BATT_MAX_MIN" ]; then
      stop_reason="lid closed on battery for $(( mins / 60 ))h $(( mins % 60 ))m"
    fi
  else
    rm -f "$LIDBATT_FILE"
  fi

  # Heat, by tier
  heat_warn=""
  if [ "$therm" = "3" ]; then
    stop_reason="the Mac is critically hot"
  elif [ "$therm" = "2" ]; then
    case "$heat_tier" in
      strict)  stop_reason="the Mac is hot (strict heat protection)" ;;
      relaxed) heat_warn="Mac is hot (serious); relaxed tier only stops at critical" ;;
      *)
        if [ "$lid_closed" = "1" ]; then
          stop_reason="the Mac is hot with the lid closed"
        else
          heat_warn="Mac is hot (serious); closing the lid now turns sleep back on"
        fi ;;
    esac
  elif [ "$therm" = "1" ] && [ "$heat_tier" = "strict" ]; then
    heat_warn="Mac is warming up (fair); strict tier stops at serious"
  fi
  if [ -n "$heat_warn" ]; then
    warnings+=("$heat_warn")
    notify_once "heat$therm" "Your Mac is getting hot. If it's closed or covered, let it breathe."
  fi

  if [ -n "$stop_reason" ]; then
    if set_state 0; then
      disabled=0
      notify "Sleep turned back on: $stop_reason."
    else
      problem="Safety stop failed ($stop_reason): turn sleep on by hand"
    fi
  fi
fi

# Sleep is on (normal): drop the stale timer and safety state
if [ "$disabled" = "0" ]; then
  if [ -f "$SESSION_FILE" ]; then
    st=$(head -c 20 "$SESSION_FILE")
    [[ "$st" =~ ^[0-9]+$ ]] && log_event "Sleep back on after $(fmt_dur $(( now - st ))) awake"
    rm -f "$SESSION_FILE"
  fi
  leave_hotspot
  rm -f "$UNTIL_FILE" "$LIDBATT_FILE" "$STATE_DIR"/warned-*
  until=""
  warnings=()
fi

fmt_left() {
  local s=$1 m
  [ "$s" -lt 0 ] && s=0
  m=$(( (s + 59) / 60 ))
  if [ "$m" -ge 60 ]; then
    printf '%dh %02dm' $(( m / 60 )) $(( m % 60 ))
  else
    printf '%dm' "$m"
  fi
}

# ---- Menu bar title ------------------------------------------------------
# White, slightly larger symbol, drawn at full resolution by SwiftBar.
BAR="sfcolor=#FFFFFF sfsize=16"
# Icon styles, picked under Settings > Menu bar icon:
#   id | name | icon while awake | icon while sleep is normal
# An icon is an SF Symbol name, or img:NAME for a drawn icon below.
ICON_STYLES=(
  "cup|Cup and saucer|cup.and.saucer.fill|moon.zzz"
  "togo|Coffee to go|img:togo-fill|img:togo-line"
  "mug|Mug|mug.fill|mug"
  "hot|Hot cup|cup.and.heat.waves.fill|cup.and.heat.waves"
  "bolt|Bolt|bolt.fill|bolt.slash"
  "eye|Eye|eye.fill|eye.slash"
  "sun|Sun and moon|sun.max.fill|moon.zzz"
)
# Drawn to-go cup (narrower than the SF bag-and-cup symbol), 18 pt @2x PNG,
# used as a template image so macOS tints it like any menu bar icon.
IMG_TOGO_FILL="iVBORw0KGgoAAAANSUhEUgAAACQAAAAkCAYAAADhAJiYAAAACXBIWXMAABYlAAAWJQFJUiTwAAAAq0lEQVR42u2WSw3AIBBEkYAEJFQCUpBQCesICUhBSssBkl56YD/NhDLJuzYv3ewszu3sfBvfoEm8pVBuXJNkS6HCECpL/6GjURkSb9T+TXZIUWZASwnBjQw2sa+vhKgtJB2XqlBQEAraY5MKqacKt0s9iXHpB+kXbyFJa5OF0CkQOq3KEaKDnneNK2R2v2A6CFYILgmtFAmlg2CFIkoHwQp5hpC33rQ4yY5qbttic7Z1knRtAAAAAElFTkSuQmCC"
IMG_TOGO_LINE="iVBORw0KGgoAAAANSUhEUgAAACQAAAAkCAYAAADhAJiYAAAACXBIWXMAABYlAAAWJQFJUiTwAAABEElEQVR42u1XwQ3DIAxkhIzACBmBETpCRmAENsgIjMAIjJIRGIHyAAmpSRvsc9RGPemets6OfSZK/XFzPAp9YTxJX2PExGQiRUTFmjwUupMMNSZKCjIDMQYtaN1pP6VDPVeqmIUxM5+4UAQFbkVvOh5uIejrPtnRUHPJ7rgDinFIh07VVyhMSMc2XYVUZIKpHkJ3CSdC/NTFa9S6cipEdPgFW01oCfNja+wmcVg5hF583znsaIea43ukIMeoMiI9qMECBFmkIM6mQD2oYQYImtFP2ExYfSvhQQ2JsfJJ8pHvBzrkr/jrcBfZxenkI8/PIOFBnGqjpCBDGNAk4UF75jhKEUHU1U9KEJpw7bX6ZTwBNWYqvq7MOI0AAAAASUVORK5CYII="
IMG_TOGO_PAIR="iVBORw0KGgoAAAANSUhEUgAAAEwAAAAkCAYAAAAjMNwcAAAACXBIWXMAABYlAAAWJQFJUiTwAAABjElEQVR42u1ZUa3EIBBEAhIqoRKQcBIqAQk4qAQkVAJSKgEJ9/pRXkhzl5TdnQ25Msl89tjO7C0DNWZgYGAAhtfBeDDdZDyfgcEeDI20imK9iYSJthGK2ZQES9V6d80s75PQRbUwKQvmGp5x6Bp767D1y3qtHVZz5RQ0H9wZs+HK/fxNCSyCdV25UIsKgGKCcLevgI7dhmBKgo2/5I9hBYgl0rGuIT1/owOJFjocF/95hUOUYCXh53MNCrN04p8EBJtAgtVmUgExlSsYCrWZlHOrRZnK2S138PDndIhDmboQbioK0dt0MdMT5pdXMrUrJIGRIX4A52zfASxYrBJ6a4eVE0OULsozBPNgwQKjSxLKVE4Wc2DBvIBg4qbODMFmsGCcnQ5qam8Z7JOZ1HeanySYuczL1kihVWNXyAxDM6ooSnjVultKVTy422HRgD+CULJYUBYsEN7nkYIF0369vKFrpGQxpyxYAnflzwjmCAM8o2u0BMGssmDdnURaD7e9R4tsHoyJYOhkBnD4A5iunnOzwiV7AAAAAElFTkSuQmCC"   # both, for the picker row
img_b64() {
  case "$1" in
    togo-fill) echo "$IMG_TOGO_FILL" ;;
    togo-line) echo "$IMG_TOGO_LINE" ;;
    togo-pair) echo "$IMG_TOGO_PAIR" ;;
  esac
}
# "sfimage=x" or "templateImage=..." for an icon spec
icon_param() {
  case "$1" in
    img:*) echo "templateImage=$(img_b64 "${1#img:}")" ;;
    *)     echo "sfimage=$1" ;;
  esac
}
ICON_FILE="$STATE_DIR/icon"
icon_id=$(head -c 20 "$ICON_FILE" 2>/dev/null | tr -d '[:space:]')
ICON_AWAKE=cup.and.saucer.fill; ICON_ASLEEP=moon.zzz
for st in "${ICON_STYLES[@]}"; do
  IFS='|' read -r id _ aw asl <<<"$st"
  if [ "$id" = "$icon_id" ]; then ICON_AWAKE=$aw; ICON_ASLEEP=$asl; fi
done
if [ -n "$problem" ]; then
  echo " | sfimage=exclamationmark.triangle $BAR"
elif [ "$disabled" = "1" ]; then
  icon=$ICON_AWAKE
  [ "${#warnings[@]}" -gt 0 ] && icon=exclamationmark.circle.fill
  if [ -n "$until" ]; then
    echo "$(fmt_left $(( until - now ))) | $(icon_param "$icon") $BAR color=#FFFFFF"
  else
    echo " | $(icon_param "$icon") $BAR"
  fi
else
  echo " | $(icon_param "$ICON_ASLEEP") $BAR"
fi
echo "---"

# One clickable menu line: act <prefix> <label> <sf symbol> <params...>
act() {
  local pre="$1" label="$2" img="$3" p="" n=1 a
  shift 3
  for a in "$@"; do p="$p param$n=$a"; n=$(( n + 1 )); done
  echo "${pre}${label} | bash=\"$0\"${p} terminal=false refresh=true sfimage=${img}"
}

# ---- Dropdown: problems and warnings first ---------------------------------
[ -n "$problem" ] && echo "$problem | sfimage=exclamationmark.triangle"
for w in "${warnings[@]}"; do
  echo "$w | sfimage=exclamationmark.circle"
done

# ---- Dropdown: quick controls ----------------------------------------------
if [ "$disabled" = "1" ]; then
  act "" "Stop now, sleep back on" stop.circle off
  if [ -n "$until" ]; then
    act "" "Add 30 minutes" plus add 1800
    act "" "Add 1 hour" plus add 3600
    act "" "Keep awake until I stop" infinity on
  else
    act "" "Stop in 30 minutes" timer on 1800
    act "" "Stop in 1 hour" timer on 3600
  fi
else
  act "" "Keep awake 30 minutes" clock on 1800
  act "" "Keep awake 1 hour" clock on 3600
  act "" "Keep awake 2 hours" clock on 7200
  act "" "Keep awake 4 hours" clock on 14400
  act "" "Keep awake until I stop" infinity on
fi
hs_name=$(hotspot_name)
if [ -n "$hs_name" ]; then
  hs_chk=false; [ -f "$HOTSPOT_AUTO_FILE" ] && hs_chk=true
  echo "Connect to hotspot when awake | bash=\"$0\" param1=hotspot terminal=false refresh=true checked=$hs_chk"
fi

# ---- Dropdown: safety summary ----------------------------------------------
echo "---"
src="power adapter"; [ "$on_battery" = "1" ] && src="battery"
lid="open"; [ "$lid_closed" = "1" ] && lid="closed"
heat_label="?"; [ -n "$therm" ] && heat_label="${THERM_NAMES[$therm]}"
tier_label=$(tr '[:lower:]' '[:upper:]' <<<"${heat_tier:0:1}")${heat_tier:1}   # bash 3.2: no ${x^}
if [ "$disabled" = "1" ]; then
  if [ -n "$problem" ] || [ "${#warnings[@]}" -gt 0 ]; then
    echo "Check warnings · lid ${lid} · heat ${heat_label} | sfimage=exclamationmark.shield"
  else
    echo "Safe · lid ${lid} · heat ${heat_label} | sfimage=checkmark.shield"
  fi
fi

# ---- Settings submenu: status (always visible here) + options --------------
echo "Settings | sfimage=gearshape"
if [ "$disabled" = "1" ]; then
  if [ -n "$until" ]; then
    echo "--Awake until $(date -r "$until" +%H:%M) · $(fmt_left $(( until - now ))) left | sfimage=clock"
  else
    echo "--Awake until you stop | sfimage=clock"
  fi
elif [ "$disabled" = "0" ]; then
  echo "--Sleep is on (normal) | sfimage=moon.zzz"
fi
echo "--Power: ${src} · sleep back on at ${BATT_STOP}% | sfimage=powerplug"
echo "--Lid: ${lid} | sfimage=laptopcomputer"
[ "$LID_BATT_MAX_MIN" -gt 0 ] && \
  echo "--Lid closed on battery: sleep back on after $(fmt_left $(( LID_BATT_MAX_MIN * 60 ))) | sfimage=timer"
echo "--Heat: ${heat_label} · ${tier_label} protection | sfimage=thermometer.medium"
if [ -z "$hs_name" ]; then
  echo "--Hotspot: not set up (see README) | sfimage=personalhotspot"
else
  hs_now="not connected"; on_hotspot && hs_now="connected"
  hs_auto="off"; [ -f "$HOTSPOT_AUTO_FILE" ] && hs_auto="on"
  echo "--Hotspot: ${hs_name} · ${hs_now} · auto-connect ${hs_auto} | sfimage=personalhotspot"
fi
alerts=$(alert_method)
case "$alerts" in
  reminders) echo "--Phone alerts: Reminders (list \"${REMINDERS_LIST}\") | sfimage=bell" ;;
  ntfy)      echo "--Phone alerts: ntfy | sfimage=bell" ;;
  *)         echo "--Phone alerts: off | sfimage=bell.slash" ;;
esac
echo "-----"
echo "--Heat protection | sfimage=thermometer.medium"
heat_desc=(
  "Strict: warn when warm, sleep back on when hot"
  "Balanced: sleep back on when hot with the lid closed"
  "Relaxed: warn when hot, sleep back on only when critical"
)
for i in 0 1 2; do
  t=${HEAT_TIERS[$i]}
  chk=false; [ "$t" = "$heat_tier" ] && chk=true
  echo "----${heat_desc[$i]} | bash=\"$0\" param1=heat param2=$t terminal=false refresh=true checked=$chk"
done
echo "--Menu bar icon | sfimage=paintbrush"
for st in "${ICON_STYLES[@]}"; do
  IFS='|' read -r id nm aw asl <<<"$st"
  chk=false; [ "$aw" = "$ICON_AWAKE" ] && [ "$asl" = "$ICON_ASLEEP" ] && chk=true
  # Each row shows both icons: awake, then sleep normal.
  if [[ "$aw" == img:* ]]; then
    base=${aw#img:}
    pic="templateImage=$(img_b64 "${base%-fill}-pair")"
    label="$nm"
  else
    pic=""; label=":${aw}: :${asl}:   $nm"
  fi
  echo "----$label | bash=\"$0\" param1=icon param2=$id terminal=false refresh=true $pic checked=$chk"
done
echo "--When the lid closes (while awake) | sfimage=laptopcomputer"
chk=true; [ -f "$LID_NOLOCK_FILE" ] && chk=false
echo "----Lock the screen | bash=\"$0\" param1=lidopt param2=lock terminal=false refresh=true checked=$chk"
chk=true; [ -f "$LID_NOSCREEN_FILE" ] && chk=false
echo "----Turn the screen off | bash=\"$0\" param1=lidopt param2=screen terminal=false refresh=true checked=$chk"
echo "--Send phone alerts via | sfimage=bell"
for m in "${ALERT_METHODS[@]}"; do
  case "$m" in
    reminders) d="Reminders (iCloud, Apple only)" ;;
    ntfy)      d="ntfy (fast; needs NTFY_TOPIC in the script)" ;;
    off)       d="Off (Mac notifications only)" ;;
  esac
  chk=false; [ "$m" = "$alerts" ] && chk=true
  if [ "$m" = ntfy ] && [ -z "$NTFY_TOPIC" ]; then
    echo "----$d | checked=false"
  else
    echo "----$d | bash=\"$0\" param1=alerts param2=$m terminal=false refresh=true checked=$chk"
  fi
done
if [ "$alerts" != off ]; then
  echo "--Send a test alert | bash=\"$0\" param1=testpush terminal=false refresh=false sfimage=bell.badge"
fi

# ---- History submenu ---------------------------------------------------------
echo "--History | sfimage=clock.arrow.circlepath"
if [ -s "$HISTORY_FILE" ]; then
  tail -n 15 "$HISTORY_FILE" | tail -r | while IFS= read -r line; do
    echo "----${line//|//} | size=12"
  done
  echo "-------"
  echo "----Open full history | bash=/usr/bin/open param1=-t param2=\"$HISTORY_FILE\" terminal=false refresh=false sfimage=doc.text"
else
  echo "----Nothing yet"
fi
