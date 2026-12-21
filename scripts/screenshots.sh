#!/usr/bin/env bash
# Screenshots of every screen in scripts/screens.txt, light and dark, from the sample account
# inside the app (Debug build, `-cordiceDemo YES`, no server).
#   scripts/screenshots.sh <path to Cordice.app> <simulator udid> <output dir>
set -euo pipefail

app="$1"
udid="$2"
out="$3"
bundle="org.cordice.app"
wait_s="${SCREEN_WAIT:-4}"
list="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/screens.txt"

xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b
xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
xcrun simctl install "$udid" "$app"

for appearance in light dark; do
  xcrun simctl ui "$udid" appearance "$appearance"
  mkdir -p "$out/$appearance"
  while IFS='|' read -r name args; do
    case "$name" in ''|'#'*) continue ;; esac
    xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true
    # shellcheck disable=SC2086 # the arguments are split on purpose
    if ! xcrun simctl launch "$udid" "$bundle" -cordiceDemo YES $args >/dev/null; then
      echo "::warning::$name: the app did not start"
      continue
    fi
    sleep "$wait_s"
    if ! xcrun simctl spawn "$udid" launchctl list 2>/dev/null | grep -q "UIKitApplication:$bundle"; then
      echo "::warning::$name ($appearance): the app quit (crash?)"
    fi
    xcrun simctl io "$udid" screenshot --type=png "$out/$appearance/$name.png" >/dev/null
    echo "$appearance/$name"
  done < "$list"
done
xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true
