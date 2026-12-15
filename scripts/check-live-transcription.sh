#!/usr/bin/env bash
# Checks live transcription against the real Mistral service with a synthetic voice.
# Needs MISTRAL_API_KEY. Records nothing and reads no Keychain item.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/.build/live-transcription"
mkdir -p "$BUILD_DIR"
TEXT="${1:-So for this problem, I would use a hash map to store the numbers I have already seen. Then for each number, I check if its complement is in the map. If it is, I return both indexes, so we only go through the list once.}"
say -o "$BUILD_DIR/speech.wav" --file-format=WAVE --data-format=LEI16@16000 "$TEXT"
swiftc -parse-as-library -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path "$ROOT_DIR/.build/preview-module-cache" \
  "$ROOT_DIR"/Sources/Voxa/{Models,AudioCaptureDevice,AudioWAVEncoder,AudioRecorder,TranscriptionClient,LiveTranscription,DictationTiming}.swift \
  "$ROOT_DIR/scripts/preview/LiveTranscriptionCheck.swift" -o "$BUILD_DIR/live-transcription-check"
"$BUILD_DIR/live-transcription-check" "$BUILD_DIR/speech.wav"
