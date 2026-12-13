#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
IOS_DIR="$ROOT_DIR/ios"
DERIVED_DIR="$ROOT_DIR/build/macos-derived"
OUT_DIR="${SSHCHAT_ARTIFACT_DIR:-$ROOT_DIR/dist-packages}"
BUNDLE_FILE="${SSHCHAT_BUNDLE_FILE:-$ROOT_DIR/dist/client-bundle.json}"
EXPORT_DESKTOP="${SSHCHAT_EXPORT_DESKTOP:-0}"

echo "==> Generating Xcode project via xcodegen..."
(cd "$IOS_DIR" && xcodegen generate)

echo "==> Building native macOS app (SSHChatMac Release)..."
xcodebuild \
  -project "$IOS_DIR/SSHChat.xcodeproj" \
  -scheme SSHChatMac \
  -configuration Release \
  -derivedDataPath "$DERIVED_DIR" \
  CODE_SIGNING_ALLOWED=NO \
  build

BUILT_APP="$DERIVED_DIR/Build/Products/Release/SSHChat.app"
if [[ ! -d "$BUILT_APP" ]]; then
  echo "ERROR: Built app not found at $BUILT_APP" >&2
  exit 1
fi

if [[ -f "$BUNDLE_FILE" ]]; then
  echo "==> Embedding client-bundle.json from $BUNDLE_FILE"
  cp "$BUNDLE_FILE" "$BUILT_APP/Contents/Resources/client-bundle.json"
fi

# Ad-hoc sign so macOS Gatekeeper / Keychain accepts the local bundle cleanly
codesign --force --deep --sign - "$BUILT_APP"

mkdir -p "$OUT_DIR"
TARGET_APP="$OUT_DIR/SSHChat.app"
TMP_APP="$OUT_DIR/.SSHChat.app.new.$$"
rm -rf "$TMP_APP"
ditto "$BUILT_APP" "$TMP_APP"
if [[ -d "$TARGET_APP" ]]; then
  OLD_APP="$OUT_DIR/.SSHChat.app.old.$$"
  mv "$TARGET_APP" "$OLD_APP"
  mv "$TMP_APP" "$TARGET_APP"
  rm -rf "$OLD_APP"
else
  mv "$TMP_APP" "$TARGET_APP"
fi

xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true
echo "==> Native macOS app exported to: $TARGET_APP"

if [[ "$EXPORT_DESKTOP" == "1" ]]; then
  DESKTOP_APP="$HOME/Desktop/SSHChat.app"
  TMP_DESK="$HOME/Desktop/.SSHChat.app.new.$$"
  ditto "$TARGET_APP" "$TMP_DESK"
  if [[ -d "$DESKTOP_APP" ]]; then
    OLD_DESK="$HOME/Desktop/.SSHChat.app.old.$$"
    mv "$DESKTOP_APP" "$OLD_DESK"
    mv "$TMP_DESK" "$DESKTOP_APP"
  else
    mv "$TMP_DESK" "$DESKTOP_APP"
  fi
  xattr -dr com.apple.quarantine "$DESKTOP_APP" 2>/dev/null || true
  echo "==> Copied to Desktop: $DESKTOP_APP"
fi
