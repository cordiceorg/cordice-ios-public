#!/usr/bin/env bash
# Fetches the E2EE core pinned in E2EE_CORE (a release asset of this repository, built by
# scripts/build-e2ee-core.sh), checks its SHA-256 and makes Vendor/CordiceE2eeFFI.xcframework (gitignored),
# which CordiceKit links. Run before `xcodegen generate`; does nothing when the framework is already there
# for the pinned commit.
set -euo pipefail

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
. "$ios_dir/E2EE_CORE"
: "${rev:?}" "${sha256:?}" "${url:?}"

vendor="$ios_dir/Vendor"
framework="$vendor/CordiceE2eeFFI.xcframework"
stamp="$vendor/.e2ee-core-rev"
if [ -d "$framework" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$rev" ]; then
  echo "E2EE core $rev: already in place"
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
zip="$ios_dir/.tools/cordice-e2ee-core-${rev:0:12}.zip"
mkdir -p "$ios_dir/.tools"
if [ ! -f "$zip" ]; then
  curl -fsSL --retry 3 -o "$zip.part" "$url"
  mv "$zip.part" "$zip"
fi
got="$(shasum -a 256 "$zip" | awk '{print $1}')"
if [ "$got" != "$sha256" ]; then
  rm -f "$zip"
  echo "error: E2EE core checksum mismatch: expected $sha256, got $got" >&2
  exit 1
fi
unzip -q "$zip" -d "$work"

# One library per platform variant: the two simulator slices become one fat library.
mkdir -p "$work/sim"
lipo -create "$work/aarch64-apple-ios-sim/libcordice_e2ee.a" "$work/x86_64-apple-ios/libcordice_e2ee.a" \
  -output "$work/sim/libcordice_e2ee.a"
rm -rf "$framework"
mkdir -p "$vendor"
xcodebuild -create-xcframework \
  -library "$work/aarch64-apple-ios/libcordice_e2ee.a" -headers "$work/include" \
  -library "$work/sim/libcordice_e2ee.a" -headers "$work/include" \
  -output "$framework"
echo "$rev" > "$stamp"
echo "E2EE core $rev → $framework"
