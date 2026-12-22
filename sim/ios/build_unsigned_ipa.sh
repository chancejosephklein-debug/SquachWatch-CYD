#!/bin/bash
# Build an unsigned SquachWatch.ipa on macOS (or a cloud macOS runner).
#
#   ./build_unsigned_ipa.sh
#
# Needs Xcode and XcodeGen (brew install xcodegen). The unsigned IPA can be
# sideloaded to one iPhone with Sideloadly/AltStore and a personal Apple ID.
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen not found. Install it with: brew install xcodegen" >&2
  exit 1
fi
if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "xcodebuild not found. Run this on macOS with Xcode installed." >&2
  exit 1
fi

xcodegen generate

xcodebuild \
  -project SquachWatch.xcodeproj \
  -scheme SquachWatch \
  -configuration Release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

rm -rf Payload SquachWatch-unsigned.ipa
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/SquachWatch.app Payload/
zip -qry SquachWatch-unsigned.ipa Payload

echo "Built $(pwd)/SquachWatch-unsigned.ipa"
