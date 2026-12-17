#!/bin/bash
# Usage: Scripts/bundle-qwen.sh [directory containing release/SHA256SUMS or SHA256SUMS]
set -euo pipefail
cd "$(dirname "$0")/.."
weights="${1:-.runtime/weights/release}"
if [[ -f "$weights/release/SHA256SUMS" ]]; then weights="$weights/release"; fi
python3 Training/verify_export.py "$weights"
bash Scripts/fetch-qwen-runtime.sh
export REPLYLOCAL_QWEN=1
config="${CONFIG:-release}"
swift build -j 3 -c "$config" --product ReplyLocalApp
build=".build/$config"
mkdir -p dist
stage=$(mktemp -d dist/.staging.XXXXXXXX)
app="$stage/ReplyLocal Qwen.app"
contents="$app/Contents"
resources="$contents/Resources"
framework="$contents/Frameworks/llama.framework"
mkdir -p "$contents/MacOS" "$contents/Frameworks" "$resources"
cp "$build/ReplyLocalApp" "$contents/MacOS/"
cp Resources/Info.plist "$contents/"
plutil -replace CFBundleIdentifier -string com.replylocal.mac.qwen "$contents/Info.plist"
plutil -replace CFBundleName -string "ReplyLocal Qwen" "$contents/Info.plist"
plutil -replace CFBundleDisplayName -string "ReplyLocal Qwen" "$contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "0.2.0" "$contents/Info.plist"
plutil -replace CFBundleVersion -string "2" "$contents/Info.plist"
cp -R .runtime/llama.xcframework/macos-arm64_x86_64/llama.framework "$framework"
cp -R "$build/GRDB_GRDB.bundle" "$resources/"
cp .build/checkouts/GRDB.swift/LICENSE "$resources/LICENSE-GRDB"
cp Resources/LICENSE-llama.cpp "$resources/"
cp "$weights/"{trained.json,LICENSE,SHA256SUMS} "$resources/"
# On APFS this creates an independent copy that shares unmodified disk blocks.
cp -c "$weights/ReplyLocal-Qwen.gguf" "$resources/"
python3 Training/verify_export.py "$resources"
identity="${CODESIGN_IDENTITY:--}"
codesign --force --sign "$identity" "$framework"
codesign --force --sign "$identity" "$resources/GRDB_GRDB.bundle"
codesign --force --sign "$identity" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
# Check the staged executable before touching any current installation.
"$contents/MacOS/ReplyLocalApp" --check-model
if [[ -e 'dist/ReplyLocal Qwen.app' ]]; then
    mv 'dist/ReplyLocal Qwen.app' "$stage/Previous.app"
    echo "Previous build saved under $stage"
fi
if ! mv "$app" dist/; then
    if [[ -d "$stage/Previous.app" ]]; then mv "$stage/Previous.app" 'dist/ReplyLocal Qwen.app'; fi
    exit 1
fi
rmdir "$stage" 2>/dev/null || true
echo 'Built dist/ReplyLocal Qwen.app'
