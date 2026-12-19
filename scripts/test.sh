#!/usr/bin/env bash
# Compiles CursorVoice core sources (excluding App.swift @main UI entry)
# together with Tests/**/*.swift and executes the automated test suite.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPLOY_TARGET="26.0"
WORK_DIR="/tmp/cursorvoice-tests"
BIN="$WORK_DIR/CursorVoiceTests"

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"

SDK="$(xcrun --show-sdk-path --sdk macosx)"

echo "==> Compiling automated test suite"
APP_SOURCES=()
while IFS= read -r -d '' file; do
  APP_SOURCES+=("$file")
done < <(find "$ROOT/Sources/CursorVoice" -name "*.swift" ! -name "App.swift" -print0)

TEST_SOURCES=()
while IFS= read -r -d '' file; do
  TEST_SOURCES+=("$file")
done < <(find "$ROOT/Tests" -name "*.swift" -print0)

swiftc \
  -target "arm64-apple-macos$DEPLOY_TARGET" \
  -sdk "$SDK" \
  -parse-as-library \
  "${APP_SOURCES[@]}" \
  "${TEST_SOURCES[@]}" \
  -o "$BIN"

echo "==> Running tests"
"$BIN" "$@"
