#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$IOS_DIR/build"
DIST_DIR="$IOS_DIR/dist"

TEAM_ID=""
EXPORT_METHOD="development"
BUNDLE_ID_OVERRIDE=""

usage() {
  cat <<'EOF'
Usage: build_ipa.sh [options]

Default mode builds a zero-certificate unsigned arm64 Release .ipa ready for
TrollStore, AltStore, SideStore, Sideloadly, or local re-signing:
  ios/dist/PictureManager-iOS-v1.13.0-unsigned.ipa

Options:
  --team <TEAM_ID>           Build a signed .xcarchive and export signed .ipa using Apple Development Team ID
  --export-method <METHOD>   Export method when --team is set (default: development; e.g. ad-hoc, app-store-connect)
                             (app-store-connect automatically uses scheme PictureManager-AppStore & config AppStore)
  --bundle-id <BUNDLE_ID>    Optional PM_BUNDLE_ID override (e.g. com.example.picturemanager)
  -h, --help                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --team)
      TEAM_ID="${2:-}"
      shift 2
      ;;
    --export-method)
      EXPORT_METHOD="${2:-development}"
      shift 2
      ;;
    --bundle-id)
      BUNDLE_ID_OVERRIDE="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option '$1'" >&2
      usage >&2
      exit 1
      ;;
  esac
done

# 1. Regenerate Xcode project from project.yml
"$SCRIPT_DIR/generate_project.sh"

mkdir -p "$BUILD_DIR" "$DIST_DIR"

EXTRA_SETTINGS=()
if [[ -n "$BUNDLE_ID_OVERRIDE" ]]; then
  EXTRA_SETTINGS+=("PM_BUNDLE_ID=$BUNDLE_ID_OVERRIDE")
fi

# Read canonical version from Base.xcconfig
MARKETING_VERSION="$(awk -F '=' '/^MARKETING_VERSION/{gsub(/[[:space:]]/, "", $2); print $2}' "$IOS_DIR/Config/Base.xcconfig")"
BUILD_NUMBER="$(awk -F '=' '/^CURRENT_PROJECT_VERSION/{gsub(/[[:space:]]/, "", $2); print $2}' "$IOS_DIR/Config/Base.xcconfig")"
MARKETING_VERSION="${MARKETING_VERSION:-1.13.0}"
BUILD_NUMBER="${BUILD_NUMBER:-43}"

verify_app_bundle() {
  local app_path="$1"
  local main_bin="$app_path/PictureManager"
  local ext_app="$app_path/PlugIns/PictureManagerKeyboard.appex"
  local ext_bin="$ext_app/PictureManagerKeyboard"
  local main_plist="$app_path/Info.plist"
  local ext_plist="$ext_app/Info.plist"

  echo "==> Verifying app bundle at $app_path"
  [[ -f "$main_bin" ]] || { echo "error: missing main binary $main_bin" >&2; exit 1; }
  [[ -f "$ext_bin" ]] || { echo "error: missing keyboard extension binary $ext_bin" >&2; exit 1; }
  [[ -f "$app_path/Assets.car" ]] || { echo "error: missing Assets.car in app bundle" >&2; exit 1; }

  # Verify arm64 Mach-O for both main app and keyboard extension
  local main_lipo ext_lipo
  main_lipo="$(lipo -info "$main_bin")"
  ext_lipo="$(lipo -info "$ext_bin")"
  echo "    Main binary: $main_lipo"
  echo "    Keyboard binary: $ext_lipo"
  [[ "$main_lipo" == *"arm64"* ]] || { echo "error: main binary is not arm64" >&2; exit 1; }
  [[ "$ext_lipo" == *"arm64"* ]] || { echo "error: keyboard extension binary is not arm64" >&2; exit 1; }
  file "$main_bin" | grep -q "Mach-O 64-bit executable arm64" || { echo "error: main binary is not a 64-bit arm64 Mach-O executable" >&2; exit 1; }
  file "$ext_bin" | grep -q "Mach-O 64-bit executable arm64" || { echo "error: keyboard binary is not a 64-bit arm64 Mach-O executable" >&2; exit 1; }

  # Verify zero custom dynamic Frameworks directory
  if [[ -d "$app_path/Frameworks" ]]; then
    local fw_entries
    fw_entries="$(find "$app_path/Frameworks" -mindepth 1 -maxdepth 1 2>/dev/null || true)"
    if [[ -n "$fw_entries" ]]; then
      echo "error: unexpected Frameworks/ contents found in app bundle:" >&2
      echo "$fw_entries" >&2
      exit 1
    fi
    rm -rf "$app_path/Frameworks"
  fi

  # Verify Info.plist fields
  local short_ver build_ver ats_loads bg_mode file_sharing open_access
  short_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$main_plist")"
  build_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$main_plist")"
  ats_loads="$(/usr/libexec/PlistBuddy -c 'Print :NSAppTransportSecurity:NSAllowsArbitraryLoads' "$main_plist")"
  bg_mode="$(/usr/libexec/PlistBuddy -c 'Print :UIBackgroundModes:0' "$main_plist")"
  file_sharing="$(/usr/libexec/PlistBuddy -c 'Print :UIFileSharingEnabled' "$main_plist")"
  open_access="$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionAttributes:RequestsOpenAccess' "$ext_plist")"

  echo "    Info.plist: version=$short_ver ($build_ver), ATS=$ats_loads, BG=$bg_mode, FileSharing=$file_sharing, KeyboardOpenAccess=$open_access"
  [[ "$short_ver" == "$MARKETING_VERSION" ]] || { echo "error: expected version $MARKETING_VERSION, got $short_ver" >&2; exit 1; }
  [[ "$build_ver" == "$BUILD_NUMBER" ]] || { echo "error: expected build $BUILD_NUMBER, got $build_ver" >&2; exit 1; }
  [[ "$ats_loads" == "true" ]] || { echo "error: expected NSAllowsArbitraryLoads=true, got $ats_loads" >&2; exit 1; }
  [[ "$bg_mode" == "processing" ]] || { echo "error: expected UIBackgroundModes[0]=processing, got $bg_mode" >&2; exit 1; }
  [[ "$file_sharing" == "true" ]] || { echo "error: expected UIFileSharingEnabled=true, got $file_sharing" >&2; exit 1; }
  [[ "$open_access" == "true" ]] || { echo "error: expected RequestsOpenAccess=true, got $open_access" >&2; exit 1; }
}

if [[ -n "$TEAM_ID" ]]; then
  ARCHIVE_SCHEME="PictureManager"
  ARCHIVE_CONFIG="Release"
  IPA_SUFFIX="signed"
  if [[ "$EXPORT_METHOD" == "app-store-connect" ]]; then
    ARCHIVE_SCHEME="PictureManager-AppStore"
    ARCHIVE_CONFIG="AppStore"
    IPA_SUFFIX="appstore"
  fi

  ARCHIVE_PATH="$BUILD_DIR/${ARCHIVE_SCHEME}.xcarchive"
  EXPORT_DIR="$BUILD_DIR/Export-${IPA_SUFFIX}"
  EXPORT_PLIST="$BUILD_DIR/ExportOptions.plist"
  rm -rf "$ARCHIVE_PATH" "$EXPORT_DIR"

  echo "==> Archiving signed ${ARCHIVE_CONFIG} build (scheme=${ARCHIVE_SCHEME}, export=${EXPORT_METHOD}) for team $TEAM_ID"
  xcodebuild \
    -project "$IOS_DIR/PictureManager.xcodeproj" \
    -scheme "$ARCHIVE_SCHEME" \
    -configuration "$ARCHIVE_CONFIG" \
    -sdk iphoneos \
    -archivePath "$ARCHIVE_PATH" \
    DEVELOPMENT_TEAM="$TEAM_ID" \
    CODE_SIGN_STYLE=Automatic \
    -allowProvisioningUpdates \
    "${EXTRA_SETTINGS[@]+"${EXTRA_SETTINGS[@]}"}" \
    clean archive

  verify_app_bundle "$ARCHIVE_PATH/Products/Applications/PictureManager.app"

  cat >"$EXPORT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>${EXPORT_METHOD}</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>teamID</key>
  <string>${TEAM_ID}</string>
  <key>stripSwiftSymbols</key>
  <true/>
</dict>
</plist>
EOF

  xcodebuild \
    -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportPath "$EXPORT_DIR" \
    -exportOptionsPlist "$EXPORT_PLIST" \
    -allowProvisioningUpdates

  SIGNED_IPA_SRC="$(find "$EXPORT_DIR" -maxdepth 1 -name '*.ipa' | head -n 1)"
  [[ -n "$SIGNED_IPA_SRC" ]] || { echo "error: signed export did not produce an .ipa file" >&2; exit 1; }

  IPA_NAME="PictureManager-iOS-v${MARKETING_VERSION}-${IPA_SUFFIX}.ipa"
  IPA_PATH="$DIST_DIR/$IPA_NAME"
  cp -f "$SIGNED_IPA_SRC" "$IPA_PATH"
else
  DERIVED_DATA="$BUILD_DIR/DerivedData-Release"
  STAGE_DIR="$(mktemp -d /tmp/pm-ios-ipa-stage-XXXXXX)"
  trap 'rm -rf "$STAGE_DIR"' EXIT INT TERM

  rm -rf "$DERIVED_DATA"
  echo "==> Building unsigned arm64 Release app (0-certificate mode)"
  xcodebuild \
    -project "$IOS_DIR/PictureManager.xcodeproj" \
    -scheme PictureManager \
    -configuration Release \
    -sdk iphoneos \
    -arch arm64 \
    -derivedDataPath "$DERIVED_DATA" \
    ONLY_ACTIVE_ARCH=NO \
    DEVELOPMENT_TEAM="" \
    PROVISIONING_PROFILE_SPECIFIER="" \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO \
    AD_HOC_CODE_SIGNING_ALLOWED=NO \
    "${EXTRA_SETTINGS[@]+"${EXTRA_SETTINGS[@]}"}" \
    clean build

  BUILT_APP="$DERIVED_DATA/Build/Products/Release-iphoneos/PictureManager.app"
  [[ -d "$BUILT_APP" ]] || { echo "error: built app not found at $BUILT_APP" >&2; exit 1; }

  mkdir -p "$STAGE_DIR/Payload"
  ditto "$BUILT_APP" "$STAGE_DIR/Payload/PictureManager.app"

  # Strip any residual signature metadata & Finder artifacts for clean re-signing
  find "$STAGE_DIR/Payload/PictureManager.app" -name "_CodeSignature" -type d -prune -exec rm -rf {} +
  find "$STAGE_DIR/Payload/PictureManager.app" -name ".DS_Store" -type f -delete

  verify_app_bundle "$STAGE_DIR/Payload/PictureManager.app"

  IPA_NAME="PictureManager-iOS-v${MARKETING_VERSION}-unsigned.ipa"
  IPA_PATH="$DIST_DIR/$IPA_NAME"
  rm -f "$IPA_PATH" "${IPA_PATH}.sha256"

  echo "==> Packaging $IPA_PATH"
  (
    cd "$STAGE_DIR"
    zip -qry "$IPA_PATH" Payload
  )
fi

echo "==> Generating & verifying SHA-256 checksum"
(
  cd "$DIST_DIR"
  shasum -a 256 "$IPA_NAME" > "${IPA_NAME}.sha256"
  shasum -a 256 -c "${IPA_NAME}.sha256"
)

echo "==> Verifying .ipa archive layout"
UNZIP_LIST="$(unzip -l "$IPA_PATH")"
echo "$UNZIP_LIST" | grep -q "Payload/PictureManager.app/PictureManager" || { echo "error: IPA missing main binary" >&2; exit 1; }
echo "$UNZIP_LIST" | grep -q "Payload/PictureManager.app/PlugIns/PictureManagerKeyboard.appex/PictureManagerKeyboard" || { echo "error: IPA missing keyboard extension binary" >&2; exit 1; }

# Ensure xcodeproj stays free of xcuserdata
rm -rf "$IOS_DIR/PictureManager.xcodeproj/xcuserdata" \
       "$IOS_DIR/PictureManager.xcodeproj/project.xcworkspace/xcuserdata"

ls -lh "$IPA_PATH" "${IPA_PATH}.sha256"
cat "${IPA_PATH}.sha256"
echo "==> Done: $IPA_PATH"
