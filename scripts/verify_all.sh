#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "=== 1/3: Swift Unit & End-to-End Pipeline Tests ==="
swift test

echo ""
echo "=== 2/3: Live Google AI Studio Multi-Model Smoke Test ==="
./scripts/test_live_models.sh

echo ""
echo "=== 3/3: Xcode macOS UI Tests (XCUITest) ==="
python3 scripts/generate_xcode_project.py
xcodebuild test \
  -project Sada.xcodeproj \
  -scheme Sada \
  -destination 'platform=macOS' \
  -derivedDataPath .build/XcodeDerivedData

echo ""
echo "All verification suites passed!"
