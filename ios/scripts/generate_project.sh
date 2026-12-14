#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is not installed. Run 'brew install xcodegen' first." >&2
  exit 1
fi

echo "==> Generating Xcode project from $IOS_DIR/project.yml"
xcodegen generate --spec "$IOS_DIR/project.yml" --project "$IOS_DIR"

# Keep generated project clean of machine-local Xcode user state
rm -rf "$IOS_DIR/PictureManager.xcodeproj/xcuserdata" \
       "$IOS_DIR/PictureManager.xcodeproj/project.xcworkspace/xcuserdata"

echo "==> Generated $IOS_DIR/PictureManager.xcodeproj"
