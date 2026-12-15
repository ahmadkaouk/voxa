#!/usr/bin/env bash
# Checks sentence fixes against the real Claude service with made-up sentences.
# Needs ANTHROPIC_API_KEY. Reads no Keychain item.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/.build/sentence-fixes"
mkdir -p "$BUILD_DIR"
sources=()
for source in "$ROOT_DIR"/Sources/Voxa/*.swift; do
  case "${source##*/}" in VoxaApp.swift) ;; *) sources+=("$source") ;; esac
done
swiftc -parse-as-library -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path "$ROOT_DIR/.build/preview-module-cache" \
  "${sources[@]}" "$ROOT_DIR/scripts/preview/SentenceFixCheck.swift" -o "$BUILD_DIR/sentence-fix-check"
"$BUILD_DIR/sentence-fix-check" "$@"
