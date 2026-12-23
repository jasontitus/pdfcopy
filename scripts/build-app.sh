#!/bin/bash
# Set SIGN_IDENTITY to a certificate name to replace the default ad-hoc signature.
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
swift build -c release --disable-sandbox
bash scripts/build-icon.sh
APP="$PWD/dist/PDFCopy.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/PDFCopy "$APP/Contents/MacOS/PDFCopy"
cp .build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Moves text saved by earlier, unsandboxed builds to where this build can manage and delete it.
cp scripts/container-migration.plist "$APP/Contents/Resources/container-migration.plist"
cp scripts/Info.plist "$APP/Contents/Info.plist"
codesign --force --options runtime --entitlements scripts/PDFCopy.entitlements \
    --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
