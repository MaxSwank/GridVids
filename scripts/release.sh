#!/usr/bin/env bash
set -euo pipefail

# GridVids Multi-Platform Release Script (Windows, macOS, iOS)
# Usage:
#   ./scripts/release.sh v1.2.0
#   ./scripts/release.sh v1.2.0 --notes "Added gesture controls"
#   ./scripts/release.sh v1.2.0 --dry-run
#   ./scripts/release.sh v1.2.0 --skip-windows

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

VERSION=""
NOTES=""
DRY_RUN=false
SKIP_MACOS=false
SKIP_IOS=false
SKIP_WINDOWS=false
SIGN_IOS=false
DRAFT=false

usage() {
  cat <<EOF
Usage: ./scripts/release.sh <version-tag> [options]

Builds Windows, macOS, and iOS releases of GridVids and publishes them to GitHub Releases.

Arguments:
  <version-tag>       Release tag (e.g. v1.0.0, v1.2.0)

Options:
  --notes "<text>"    Custom release notes (default: auto-generated from commits)
  --draft             Create the GitHub release as a draft
  --dry-run           Build and package all artifacts locally without pushing to GitHub
  --sign-ios          Code-sign the iOS build (default: unsigned IPA for sideloading)
  --skip-windows      Skip building the Windows release
  --skip-macos        Skip building the macOS release
  --skip-ios          Skip building the iOS release
  -h, --help          Show this help message

Prerequisites:
  - macOS with Xcode installed (for macOS & iOS builds)
  - .NET 10 SDK installed (for Windows cross-compilation: brew install --cask dotnet-sdk)
  - GitHub CLI installed & authenticated (brew install gh && gh auth login)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --notes)
      NOTES="${2:-}"
      shift 2
      ;;
    --draft)
      DRAFT=true
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --sign-ios)
      SIGN_IOS=true
      shift
      ;;
    --skip-windows)
      SKIP_WINDOWS=true
      shift
      ;;
    --skip-macos)
      SKIP_MACOS=true
      shift
      ;;
    --skip-ios)
      SKIP_IOS=true
      shift
      ;;
    -*)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
    *)
      if [[ -z "$VERSION" ]]; then
        VERSION="$1"
      else
        echo "Unexpected argument: $1" >&2
        usage
        exit 1
      fi
      shift
      ;;
  esac
done

if [[ -z "$VERSION" ]]; then
  echo "Error: Please provide a version tag (e.g. ./scripts/release.sh v1.0.0)" >&2
  usage
  exit 1
fi

# Strip leading 'v' for numeric version strings if needed
NUMERIC_VERSION="${VERSION#v}"

DIST_DIR="$ROOT_DIR/dist/$VERSION"
BUILD_DIR="$DIST_DIR/.build"
rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR" "$BUILD_DIR"

ARTIFACTS=()

echo "============================================================"
echo " GridVids Release Builder: $VERSION"
echo "============================================================"

# ------------------------------------------------------------------------------
# Pre-flight checks
# ------------------------------------------------------------------------------
if [[ "$DRY_RUN" == false ]]; then
  if ! command -v gh >/dev/null 2>&1; then
    echo "Error: GitHub CLI (gh) is not installed." >&2
    echo "Install it with:  brew install gh" >&2
    echo "Then sign in:     gh auth login" >&2
    exit 1
  fi
  if ! gh auth status >/dev/null 2>&1; then
    echo "Error: GitHub CLI is not authenticated. Run: gh auth login" >&2
    exit 1
  fi
fi

if [[ "$SKIP_MACOS" == false || "$SKIP_IOS" == false ]]; then
  if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "Error: xcodebuild not found. Install Xcode to build macOS/iOS." >&2
    exit 1
  fi
fi

if [[ "$SKIP_WINDOWS" == false ]]; then
  if ! command -v dotnet >/dev/null 2>&1 || ! dotnet --list-sdks | awk -F. '{ if ($1 >= 10) found=1 } END { exit !found }'; then
    echo "Note: .NET 10+ SDK is not installed locally — skipping local Windows zip."
    echo "      GitHub Actions (.github/workflows/windows-release.yml) will automatically"
    echo "      build and attach GridVids_Setup.exe when the release is published."
    SKIP_WINDOWS=true
  fi
fi

# ------------------------------------------------------------------------------
# 1. Build macOS (.zip)
# ------------------------------------------------------------------------------
if [[ "$SKIP_MACOS" == false ]]; then
  echo ""
  echo "▶ Building macOS Release..."
  xcodebuild \
    -project "$ROOT_DIR/macos/GridVids.xcodeproj" \
    -scheme GridVids \
    -destination 'platform=macOS' \
    -configuration Release \
    -derivedDataPath "$BUILD_DIR/macos" \
    -allowProvisioningUpdates \
    build

  MACOS_APP="$BUILD_DIR/macos/Build/Products/Release/GridVids.app"
  if [[ ! -d "$MACOS_APP" ]]; then
    echo "Error: macOS GridVids.app not found at $MACOS_APP" >&2
    exit 1
  fi

  MACOS_ZIP="$DIST_DIR/GridVids-${VERSION}-macOS.zip"
  ditto -c -k --sequesterRsrc --keepParent "$MACOS_APP" "$MACOS_ZIP"
  ARTIFACTS+=("$MACOS_ZIP")
  echo "✓ Packaged macOS: $MACOS_ZIP"
fi

# ------------------------------------------------------------------------------
# 2. Build iOS (.ipa)
# ------------------------------------------------------------------------------
if [[ "$SKIP_IOS" == false ]]; then
  echo ""
  echo "▶ Building iOS Release..."
  IOS_SIGN_ARGS=()
  if [[ "$SIGN_IOS" == false ]]; then
    IOS_SIGN_ARGS=(CODE_SIGNING_ALLOWED=NO)
  else
    IOS_SIGN_ARGS=(-allowProvisioningUpdates)
  fi

  xcodebuild \
    -project "$ROOT_DIR/ios/GridVids.xcodeproj" \
    -scheme GridVids \
    -destination 'generic/platform=iOS' \
    -configuration Release \
    -derivedDataPath "$BUILD_DIR/ios" \
    "${IOS_SIGN_ARGS[@]}" \
    build

  IOS_APP="$BUILD_DIR/ios/Build/Products/Release-iphoneos/GridVids.app"
  if [[ ! -d "$IOS_APP" ]]; then
    echo "Error: iOS GridVids.app not found at $IOS_APP" >&2
    exit 1
  fi

  PAYLOAD_DIR="$BUILD_DIR/ios-ipa/Payload"
  mkdir -p "$PAYLOAD_DIR"
  cp -R "$IOS_APP" "$PAYLOAD_DIR/GridVids.app"

  IOS_IPA="$DIST_DIR/GridVids-${VERSION}-iOS.ipa"
  (cd "$BUILD_DIR/ios-ipa" && zip -qry "$IOS_IPA" Payload)
  ARTIFACTS+=("$IOS_IPA")
  echo "✓ Packaged iOS: $IOS_IPA"
fi

# ------------------------------------------------------------------------------
# 3. Build Windows (win-x64 portable .zip)
# ------------------------------------------------------------------------------
if [[ "$SKIP_WINDOWS" == false ]]; then
  echo ""
  echo "▶ Building Windows (win-x64) Release..."
  WIN_OUT="$BUILD_DIR/win-x64"
  dotnet publish "$ROOT_DIR/GridPlayer/GridVids.csproj" \
    -c Release \
    -r win-x64 \
    --self-contained true \
    -p:Version="$NUMERIC_VERSION" \
    -o "$WIN_OUT"

  WIN_ZIP="$DIST_DIR/GridVids-${VERSION}-Windows-x64.zip"
  (cd "$WIN_OUT" && zip -qry "$WIN_ZIP" .)
  ARTIFACTS+=("$WIN_ZIP")
  echo "✓ Packaged Windows: $WIN_ZIP"
fi

# Clean up intermediate build files, keeping only final release archives
rm -rf "$BUILD_DIR"

if [[ ${#ARTIFACTS[@]} -eq 0 ]]; then
  echo "Error: No artifacts were built (all platforms skipped)." >&2
  exit 1
fi

echo ""
echo "============================================================"
echo " Built Release Artifacts in $DIST_DIR:"
for artifact in "${ARTIFACTS[@]}"; do
  ls -lh "$artifact"
done
echo "============================================================"

# ------------------------------------------------------------------------------
# 4. Publish to GitHub Releases
# ------------------------------------------------------------------------------
if [[ "$DRY_RUN" == true ]]; then
  echo ""
  echo "Dry run complete — skipped pushing to GitHub."
  exit 0
fi

echo ""
echo "▶ Publishing release $VERSION to GitHub..."

# Ensure latest commits are pushed so the tag points to a pushed commit
CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [[ -n "$(git status --porcelain)" ]]; then
  echo "Warning: You have uncommitted changes in your working tree."
  echo "The GitHub release tag will point to the current HEAD ($(git rev-parse --short HEAD))."
fi

GH_ARGS=(release create "$VERSION" "${ARTIFACTS[@]}" --title "GridVids $VERSION" --target "$CURRENT_BRANCH")
if [[ -n "$NOTES" ]]; then
  GH_ARGS+=(--notes "$NOTES")
else
  GH_ARGS+=(--generate-notes)
fi
if [[ "$DRAFT" == true ]]; then
  GH_ARGS+=(--draft)
fi

gh "${GH_ARGS[@]}"

echo ""
echo "✓ Release $VERSION published to GitHub!"
