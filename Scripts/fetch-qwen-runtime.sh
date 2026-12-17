#!/bin/bash
# macOS slice of the official llama.cpp release. Model weights are prepared separately.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .runtime
if [[ -e .runtime/llama.xcframework ]]; then
    echo "2b8823329b5a090aabde95ae2d1dea50a0218bfc1f79c536f34a7b69da21ad68  .runtime/llama.xcframework/macos-arm64_x86_64/llama.framework/llama" | shasum -a 256 -c -
    exit 0
fi
temp=$(mktemp -d .runtime/download.XXXXXXXX)
trap 'rm -f "$temp/runtime.zip"' EXIT
curl --fail --location --retry 3 -o "$temp/runtime.zip" \
  https://github.com/ggml-org/llama.cpp/releases/download/b13391/llama-b13391-xcframework.zip
echo "b71ee308190d84044eb79d5e948b3e5dc2cdb0ec3e75300cd23d90d35baab2e7  $temp/runtime.zip" | shasum -a 256 -c -
unzip -q "$temp/runtime.zip" 'build-apple/llama.xcframework/Info.plist' \
    'build-apple/llama.xcframework/macos-arm64_x86_64/llama.framework/*' -d "$temp"
mv "$temp/build-apple/llama.xcframework" .runtime/
