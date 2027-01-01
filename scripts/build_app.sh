#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Sada"
DESTINATION="$ROOT_DIR/${APP_NAME}.app"
SIGNING_IDENTITY=""
SIGNING_TEAM=""
source "$ROOT_DIR/scripts/config.env"
LOCAL_SIGNING="$ROOT_DIR/scripts/signing.local.env"
if [[ -f "$LOCAL_SIGNING" ]]; then
  source "$LOCAL_SIGNING"
fi
if [[ -n "$SIGNING_IDENTITY" ]]; then
  # A configured identity must exist. Never fall back to ad-hoc silently.
  IDENTITY_HASH="$(security find-identity -v -p codesigning | awk -F'"' -v name="$SIGNING_IDENTITY" '$2 == name {print $1}' | awk '{print $2}')"
  if [[ ! "$IDENTITY_HASH" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    echo "Expected one valid signing identity: $SIGNING_IDENTITY. Check Keychain and scripts/signing.local.env." >&2
    exit 1
  fi
  if [[ -z "$SIGNING_TEAM" ]]; then
    echo "SIGNING_TEAM is required when SIGNING_IDENTITY is set (scripts/signing.local.env)." >&2
    exit 1
  fi
else
  IDENTITY_HASH="-"
  echo "warning: no SIGNING_IDENTITY in scripts/signing.local.env; using an ad-hoc signature." >&2
  echo "warning: macOS may ask for Microphone and Accessibility permissions again after each rebuild." >&2
fi
BUILD_CONFIG="${1:-release}"

echo "Building ${APP_NAME} (${BUILD_CONFIG})..."
cd "$ROOT_DIR"
swift build -c "$BUILD_CONFIG" --product "$APP_NAME"

BIN_PATH="$ROOT_DIR/.build/${BUILD_CONFIG}/${APP_NAME}"
if [[ ! -f "$BIN_PATH" ]]; then
  BIN_PATH="$(swift build -c "$BUILD_CONFIG" --show-bin-path)/${APP_NAME}"
fi

STAGING="$(mktemp -d "$ROOT_DIR/.build/package.XXXXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
APP_BUNDLE="$STAGING/$APP_NAME.app"
echo "Packaging $DESTINATION..."
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

# Generate crisp native .icns icon
TMP_ICONSET="$STAGING/AppIcon.iconset"
rm -rf "$TMP_ICONSET"
swift "$ROOT_DIR/scripts/generate_icon.swift" "$TMP_ICONSET"
iconutil -c icns "$TMP_ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$TMP_ICONSET"

PLIST="$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/Resources/Info.plist" "$PLIST"
plutil -replace CFBundleExecutable -string "$APP_NAME" "$PLIST"
plutil -replace CFBundleName -string "$APP_NAME" "$PLIST"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$PLIST"
plutil -insert CFBundleIconFile -string AppIcon "$PLIST"

echo "Signing with ${SIGNING_IDENTITY:-ad-hoc signature}..."
codesign --force --sign "$IDENTITY_HASH" --identifier "$BUNDLE_ID" "$APP_BUNDLE"
if [[ -n "$SIGNING_IDENTITY" ]]; then
  codesign --verify --strict --deep -R="identifier \"$BUNDLE_ID\" and anchor apple generic and certificate leaf[subject.OU] = \"$SIGNING_TEAM\"" "$APP_BUNDLE"
else
  codesign --verify --strict --deep "$APP_BUNDLE"
fi

# Swap bundles on the same volume only after signature verification succeeds.
if [[ -e "$DESTINATION" ]]; then
  swift -e '
    import Darwin
    guard renamex_np(CommandLine.arguments[1], CommandLine.arguments[2], UInt32(RENAME_SWAP)) == 0 else {
        perror("Unable to swap Sada bundles")
        exit(1)
    }
  ' "$APP_BUNDLE" "$DESTINATION"
else
  mv "$APP_BUNDLE" "$DESTINATION"
fi
echo "Built and signed: $DESTINATION"
