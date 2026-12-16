#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 || ! "$1" =~ ^(install|uninstall|start|stop|status)$ ]]; then
  echo "Usage: bash $0 {install|uninstall|start|stop|status} <Rime user directory>" >&2
  exit 2
fi

action=$1
logical=$(/usr/bin/python3 -c 'import os, sys; print(os.path.abspath(os.path.expanduser(sys.argv[1])))' "$2")
record_hash=$(printf '%s' "$logical" | shasum -a 256 | cut -d ' ' -f 1)
records="$HOME/Library/Application Support/RimeCloudPinyinAsync"
record="$records/$record_hash"
domain="gui/$(id -u)"
prefix="io.github.skykeyjoker.rime-cloud-pinyin-async."

if [[ -f "$record" ]]; then
  IFS= read -r label < "$record"
elif [[ -d "$logical" ]]; then
  directory=$(cd "$logical" && pwd -P)
  hash=$(printf '%s' "$directory" | shasum -a 256 | cut -d ' ' -f 1)
  label="$prefix$hash"
else
  echo "No installation record for: $logical" >&2
  exit 1
fi
if [[ ! "$label" =~ ^io\.github\.skykeyjoker\.rime-cloud-pinyin-async\.[a-f0-9]{64}$ ]]; then
  echo "Invalid installation record: $record" >&2
  exit 1
fi
agent="$HOME/Library/LaunchAgents/$label.plist"

if [[ "$action" == status ]]; then
  launchctl print "$domain/$label"
  exit 0
fi
if [[ "$action" == stop ]]; then
  launchctl disable "$domain/$label"
  if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout "$domain/$label"
  fi
  exit 0
fi
if [[ "$action" == start ]]; then
  [[ -f "$agent" ]] || { echo "Agent is missing: $agent" >&2; exit 1; }
  launchctl enable "$domain/$label"
  if ! launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootstrap "$domain" "$agent"
  fi
  exit 0
fi

if [[ "$action" == install ]]; then
  directory=$(cd "$logical" && pwd -P)
  helper="$directory/cloud_pinyin_async_helper"
  [[ -x "$helper" ]] || { echo "Helper is missing or not executable: $helper" >&2; exit 1; }
fi
if launchctl print "$domain/$label" >/dev/null 2>&1; then
  launchctl bootout "$domain/$label"
fi
if [[ "$action" == uninstall ]]; then
  rm -f "$agent" "$record"
  echo "Removed launchd agent: $label"
  exit 0
fi

# Retire only a legacy instance holding this directory's lock and running this helper.
lock="$directory/cloud_pinyin_async.lock"
if [[ -e "$lock" ]]; then
  holders=$(lsof -a -t -u "$(id -un)" "$lock" 2>/dev/null) || {
    code=$?
    if [[ "$code" -ne 1 ]]; then echo "Cannot inspect helper lock" >&2; exit "$code"; fi
    holders=
  }
  while IFS= read -r pid; do
    [[ -n "$pid" ]] || continue
    executable=$(ps -p "$pid" -o comm= | sed 's/^[[:space:]]*//')
    if [[ "$executable" != "$helper" ]]; then
      echo "Unexpected process holds the helper lock: $pid" >&2
      exit 1
    fi
    kill "$pid"
    for _ in {1..50}; do
      if ! kill -0 "$pid" 2>/dev/null; then break; fi
      sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
      echo "Legacy helper did not exit: $pid" >&2
      exit 1
    fi
  done <<< "$holders"
fi

hash=$(printf '%s' "$directory" | shasum -a 256 | cut -d ' ' -f 1)
new_label="$prefix$hash"
if [[ "$label" != "$new_label" ]]; then rm -f "$agent"; fi
label="$new_label"
agent="$HOME/Library/LaunchAgents/$label.plist"
mkdir -p "$(dirname "$agent")" "$records"
temporary=$(mktemp "${agent}.XXXXXX")
trap 'rm -f "$temporary"' EXIT
plutil -create xml1 "$temporary"
plutil -insert Label -string "$label" "$temporary"
plutil -insert ProgramArguments -json '[]' "$temporary"
plutil -insert ProgramArguments.0 -string "$helper" "$temporary"
plutil -insert ProgramArguments.1 -string "$directory" "$temporary"
plutil -insert RunAtLoad -bool true "$temporary"
plutil -insert KeepAlive -bool true "$temporary"
plutil -insert ThrottleInterval -integer 60 "$temporary"
mv -f "$temporary" "$agent"
printf '%s\n' "$label" > "$record"
launchctl enable "$domain/$label"
launchctl bootstrap "$domain" "$agent"
echo "Started launchd agent: $label"
