#!/usr/bin/env bash
# Generates Swift sources for the Cordice RPC schema (proto/cordice/v1/*.proto) into
# Cordice/Generated/ (gitignored). Run before `xcodegen generate`.
#
# Needs `protoc` (brew install protobuf) and `protoc-gen-swift` of exactly the version the
# app links (SWIFT_PROTOBUF_VERSION, the same as `exactVersion` in project.yml): generated
# code and the SwiftProtobuf runtime must match. If the `protoc-gen-swift` on PATH
# (brew install swift-protobuf) is another version, the script builds the pinned one
# from source once (needs Xcode / a Swift toolchain) into .tools/.
set -euo pipefail

SWIFT_PROTOBUF_VERSION="1.32.0"

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
repo_root="$ios_dir"
proto_root="$repo_root/proto"
out_dir="$ios_dir/Cordice/Generated"
tools_dir="$ios_dir/.tools"

if ! command -v protoc >/dev/null 2>&1; then
  echo "error: protoc not found — install with: brew install protobuf" >&2
  exit 1
fi

plugin_version() {
  "$1" --version 2>/dev/null | awk '{print $NF}'
}

plugin=""
if command -v protoc-gen-swift >/dev/null 2>&1 \
  && [ "$(plugin_version "$(command -v protoc-gen-swift)")" = "$SWIFT_PROTOBUF_VERSION" ]; then
  plugin="$(command -v protoc-gen-swift)"
fi

if [ -z "$plugin" ]; then
  cached="$tools_dir/swift-protobuf-$SWIFT_PROTOBUF_VERSION/.build/release/protoc-gen-swift"
  if [ ! -x "$cached" ]; then
    echo "Building protoc-gen-swift $SWIFT_PROTOBUF_VERSION (one time)…"
    mkdir -p "$tools_dir"
    src="$tools_dir/swift-protobuf-$SWIFT_PROTOBUF_VERSION"
    rm -rf "$src"
    git clone --quiet --depth 1 --branch "$SWIFT_PROTOBUF_VERSION" \
      https://github.com/apple/swift-protobuf.git "$src"
    (cd "$src" && swift build -c release --product protoc-gen-swift)
  fi
  plugin="$cached"
fi

rm -rf "$out_dir"
mkdir -p "$out_dir"

# Public visibility: the types live in the CordiceKit framework and are used by the app.
# PathToUnderscores: cordice/v1/rpc.proto → cordice_v1_rpc.pb.swift (one flat folder).
protoc \
  --plugin=protoc-gen-swift="$plugin" \
  --proto_path="$proto_root" \
  --swift_out="$out_dir" \
  --swift_opt=Visibility=Public \
  --swift_opt=FileNaming=PathToUnderscores \
  "$proto_root"/cordice/v1/*.proto

count="$(find "$out_dir" -name '*.pb.swift' | wc -l | tr -d ' ')"
echo "Generated $count files with protoc-gen-swift $(plugin_version "$plugin") in ${out_dir#"$repo_root"/}"
