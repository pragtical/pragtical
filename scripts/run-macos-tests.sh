#!/bin/bash
# Run macOS Lua tests under pdlinux with a private profile.
set -euo pipefail
ulimit -c 0

bundle=$(realpath "${1:?Usage: $0 APP_BUNDLE [TEST_PATH]}")
test_path=$(realpath "${2:-scripts/lua/tests}")
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
loader=${PDLINUX_BIN:?Set PDLINUX_BIN to the pdlinux executable}
runtime=${PDLINUX_ROOT:?Set PDLINUX_ROOT to the PureDarwin userland}
test -x "$loader"
test -f "$bundle/Contents/MacOS/pragtical"
test -e "$test_path"
chmod +x "$bundle/Contents/MacOS/pragtical"

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT
mkdir -p "$work_dir/user" "$work_dir/state" "$work_dir/runtime"
chmod 700 "$work_dir/runtime"
log_dir=${RUNNER_TEMP:-$work_dir}/macos-test-logs
mkdir -p "$log_dir"
timeout --kill-after=5s 600s env -i \
  PATH=/usr/bin:/bin HOME=/var/root USER=root LOGNAME=root LANG=en_US.UTF-8 \
  TMPDIR=/tmp PWD="/Volumes/Linux$PWD" \
  PDLINUX_ROOTLESS=1 PDLINUX_ROOT="$runtime" PDLINUX_STATE="$work_dir/state" \
  XDG_RUNTIME_DIR="$work_dir/runtime" SDL_VIDEO_DRIVER=dummy SDL_AUDIO_DRIVER=dummy \
  PRAGTICAL_RENDERER=surface PRAGTICAL_SCALE=1 \
  PRAGTICAL_USERDIR="/Volumes/Linux$work_dir/user" \
  PRAGTICAL_TEST_PATH="/Volumes/Linux$test_path" \
  "$loader" "$bundle/Contents/MacOS/pragtical" run -n \
  "/Volumes/Linux$script_dir/lua/macos-tests.lua" 2>&1 | tee "$log_dir/results.log"
grep -q 'Ran [0-9][0-9]* tests in ' "$log_dir/results.log"
