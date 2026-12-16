#!/bin/bash
set -euo pipefail
script_dir=$(cd "$(dirname "$0")" && pwd)
root=$(mktemp -d "${TMPDIR:-/tmp}/rime service test.XXXXXX")
installed=false
test_pid=
cleanup() {
  if [[ -n "$test_pid" ]] && kill -0 "$test_pid" 2>/dev/null; then
    kill "$test_pid"
    wait "$test_pid" || true
  fi
  if [[ "$installed" == true ]]; then bash "$script_dir/manage-helper.sh" uninstall "$root"; fi
  rm -rf "$root" "$root.moved"
}
trap cleanup EXIT

swiftc -O "$script_dir/helper/CloudPinyinAsyncHelper.swift" -o "$root/cloud_pinyin_async_helper"
printf 'expired-before-start\tjiuqingqiu\tjiuqingqiu\t100\t500\t5\t5\n' > "$root/cloud_pinyin_async.request"
touch -t 200001010000 "$root/cloud_pinyin_async.request"
bash "$script_dir/manage-helper.sh" install "$root"
installed=true
for _ in {1..100}; do
  [[ -f "$root/cloud_pinyin_async.heartbeat" ]] && break
  sleep 0.2
done
[[ -f "$root/cloud_pinyin_async.heartbeat" ]] || { echo 'launchd helper did not start' >&2; exit 1; }
hash=$(printf '%s' "$(cd "$root" && pwd -P)" | shasum -a 256 | cut -d ' ' -f 1)
service="gui/$(id -u)/io.github.skykeyjoker.rime-cloud-pinyin-async.$hash"
pid=$(launchctl print "$service" | awk '/pid =/ { print $3; exit }')
[[ -n "$pid" ]] || { echo 'launchd helper has no running PID' >&2; exit 1; }
for _ in {1..100}; do
  grep -q 'query expired before start id=expired-before-start' "$root/cloud_pinyin_async.log" 2>/dev/null && break
  sleep 0.1
done
grep -q 'query expired before start id=expired-before-start' "$root/cloud_pinyin_async.log"
[[ ! -e "$root/cloud_pinyin_async.response" ]] || { echo 'Expired request produced a response' >&2; exit 1; }
kill -KILL "$pid"
new_pid=
for _ in {1..160}; do
  new_pid=$(launchctl print "$service" 2>/dev/null | awk '/pid =/ { print $3; exit }') || true
  if [[ -n "$new_pid" && "$new_pid" != "$pid" ]]; then break; fi
  sleep 0.5
done
[[ -n "$new_pid" && "$new_pid" != "$pid" ]] || { echo 'launchd did not recover the helper' >&2; exit 1; }
mv "$root" "$root.moved"
bash "$script_dir/manage-helper.sh" uninstall "$root"
installed=false
if kill -0 "$new_pid" 2>/dev/null; then
  echo 'launchd helper survived uninstall' >&2
  exit 1
fi
test_dir="$root.moved/network-test"
mkdir "$test_dir"
"$root.moved/cloud_pinyin_async_helper" "$test_dir" --test-mode &
test_pid=$!
for _ in {1..100}; do
  [[ -f "$test_dir/cloud_pinyin_async.heartbeat" ]] && break
  sleep 0.1
done
heartbeat_before=$(cat "$test_dir/cloud_pinyin_async.heartbeat")
printf 'slow-expired\tceshi\tceshi\t100\t500\t5\t5\n' > "$test_dir/cloud_pinyin_async.request"
for _ in {1..100}; do
  grep -q 'query begin id=slow-expired' "$test_dir/cloud_pinyin_async.log" 2>/dev/null && break
  sleep 0.1
done
grep -q 'query begin id=slow-expired' "$test_dir/cloud_pinyin_async.log"
sleep 3
heartbeat_after=$(cat "$test_dir/cloud_pinyin_async.heartbeat")
[[ "$heartbeat_before" != "$heartbeat_after" ]] || { echo 'Heartbeat stopped during blocked network work' >&2; exit 1; }
sleep 2
[[ ! -e "$test_dir/cloud_pinyin_async.response" ]] || { echo 'Late network result was published' >&2; exit 1; }
printf 'fresh-request\tceshi\tceshi\t100\t5000\t5\t5\n' > "$test_dir/cloud_pinyin_async.request"
for _ in {1..80}; do
  [[ -f "$test_dir/cloud_pinyin_async.response" ]] && break
  sleep 0.1
done
grep -q 'fresh-request' "$test_dir/cloud_pinyin_async.response"
echo 'macOS helper service regression: PASS'
