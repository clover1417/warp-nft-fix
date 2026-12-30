#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# asciinema rec --cols 92 --rows 26 -c './docs/demo.sh || rm -f demo.cast' demo.cast
# agg --theme github-dark --speed 2 --idle-time-limit 1 --last-frame-duration 5 demo.cast docs/demo.gif
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
check="echo 'table inet test { chain test { reject; }; }' | sudo nft -c -f - && echo works"

die() { echo "$*" >&2; exit 1; }
connected() { grep -Eqi '^(Status update:[[:space:]]*)?Connected[[:space:]]*$' <<< "${1%%$'\n'*}"; }
not_connected() { ! connected "$1" || die 'WARP is already connected.'; }
works() { [[ $1 == works ]]; }
prompt() { printf '\033[32m$ \033[0m'; }
start() { printf '\033[2J\033[H'; show 'uname -r'; }
show() {
  local i output
  prompt
  for ((i=0; i<${#1}; i++)); do
    printf '%s' "${1:i:1}"
    sleep "0.0$((20 + RANDOM % 25))"
  done
  sleep 0.3; echo
  case ${2:-} in
    '') bash -c "$1" ;;
    fails) if bash -c "$1"; then exit 1; fi ;;
    *) output=$(bash -c "$1")
       printf '%s\n' "$output"
       "$2" "$output" ;;
  esac
  sleep 2
}

sudo -v
bash -c "$check" >/dev/null 2>&1 && die 'The rule already works. Run sudo ./uninstall.sh first.'
if command -v warp-cli >/dev/null; then
  { warp-cli mode warp && warp-cli disconnect; } >/dev/null 2>&1 ||
    die 'Could not prepare WARP. Check that WARP is registered and warp-svc is running.'
  start
  show 'warp-cli connect'
  show 'warp-cli status' not_connected
  show 'sudo ./install.sh'
  show 'warp-cli connect'
  for ((i=1; i<=10; i++)); do
    status=$(warp-cli status 2>/dev/null) && connected "$status" && break
    (( i < 10 )) || die 'WARP did not connect within 20 seconds.'
    sleep 2
  done
  show 'warp-cli status' connected
else
  start
  show "$check" fails
  show 'sudo ./install.sh'
  show "$check" works
fi
prompt
