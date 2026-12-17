#!/usr/bin/env bash
#
# Builds ReplyLocalApp with SwiftPM and assembles a runnable .app bundle, then
# code-signs it so macOS TCC (Full Disk Access, Accessibility) can be granted.
#
# Usage:
#   Scripts/bundle.sh                      # debug build, ad-hoc signature
#   CONFIG=release Scripts/bundle.sh       # release build
#   CODESIGN_IDENTITY="Apple Development: you@example.com" Scripts/bundle.sh
#   HARDENED=1 Scripts/bundle.sh           # add hardened runtime (for notarization)
#   REPLYLOCAL_ENABLE_MLX=1 Scripts/bundle.sh   # link real MLX inference (needs full Xcode)
#
set -euo pipefail

if [[ "${REPLYLOCAL_QWEN:-0}" == 1 ]]; then
  exec bash "$(dirname "$0")/bundle-qwen.sh" "$@"
fi

CONFIG="${CONFIG:-debug}"
APP_NAME="ReplyLocal"
EXECUTABLE="ReplyLocalApp"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="${ROOT}/dist"
APP="${DIST}/${APP_NAME}.app"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"   # "-" == ad-hoc

if [[ "${REPLYLOCAL_ENABLE_MLX:-0}" == "1" ]]; then
  # MLX requires Metal shader compilation, which only xcodebuild performs (it
  # produces mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib).
  SMOKE_EXECUTABLE="MLXSmoke"
  XCCONFIG="Release"; [[ "${CONFIG}" == "debug" ]] && XCCONFIG="Debug"
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
  echo "==> Building (${XCCONFIG}) via xcodebuild [MLX]"
  # XCB_SETTINGS lets a caller lower the compiler's memory footprint on RAM-starved
  # machines (e.g. "-jobs 2 SWIFT_OPTIMIZATION_LEVEL=-Onone SWIFT_COMPILATION_MODE=incremental"),
  # which avoids OOM/jetsam kills during the -O whole-module Swift compile.
  xcodebuild -scheme "${EXECUTABLE}" -destination 'platform=macOS' \
    -derivedDataPath "${ROOT}/.xcbuild" -configuration "${XCCONFIG}" \
    -skipMacroValidation ${XCB_SETTINGS:-} CODE_SIGNING_ALLOWED=NO build
  xcodebuild -scheme "${SMOKE_EXECUTABLE}" -destination 'platform=macOS' \
    -derivedDataPath "${ROOT}/.xcbuild" -configuration "${XCCONFIG}" \
    -skipMacroValidation ${XCB_SETTINGS:-} CODE_SIGNING_ALLOWED=NO build
  BUILD_DIR="${ROOT}/.xcbuild/Build/Products/${XCCONFIG}"
else
  echo "==> Building (${CONFIG}) via swift build"
  swift build -c "${CONFIG}" --product "${EXECUTABLE}"
  BUILD_DIR="${ROOT}/.build/${CONFIG}"
fi

echo "==> Assembling ${APP}"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"

cp "${BUILD_DIR}/${EXECUTABLE}" "${APP}/Contents/MacOS/${EXECUTABLE}"
cp "${ROOT}/Resources/Info.plist" "${APP}/Contents/Info.plist"

# Resource bundles go in Contents/Resources so the app's main-bundle resourceURL
# resolves them. This is REQUIRED for MLX: mlx-swift's metallib loader searches
# the main bundle's resourceURL for mlx-swift_Cmlx.bundle/.../default.metallib;
# placing it in Contents/MacOS makes generation crash with
# "Failed to load the default metallib". Skip test target bundles.
shopt -s nullglob
for b in "${BUILD_DIR}"/*.bundle; do
  case "$(basename "${b}")" in
    *Tests*) continue ;;
  esac
  cp -R "${b}" "${APP}/Contents/Resources/"
done
# Copy any runtime dylibs next to the executable (dyld @executable_path).
for dylib in "${BUILD_DIR}"/*.dylib; do
  cp "${dylib}" "${APP}/Contents/MacOS/"
done
shopt -u nullglob

SIGN_OPTS=(--force)
if [[ "${HARDENED:-0}" == "1" ]]; then
  SIGN_OPTS+=(--options runtime)
fi

echo "==> Signing (identity: ${CODESIGN_IDENTITY})"
shopt -s nullglob
for nested in "${APP}/Contents/Resources"/*.bundle "${APP}/Contents/MacOS"/*.dylib; do
  codesign "${SIGN_OPTS[@]}" --sign "${CODESIGN_IDENTITY}" "${nested}"
done
shopt -u nullglob

codesign "${SIGN_OPTS[@]}" \
  --entitlements "${ROOT}/Resources/ReplyLocal.entitlements" \
  --sign "${CODESIGN_IDENTITY}" "${APP}"

echo "==> Verifying signature"
codesign --verify --verbose=2 "${APP}"

echo ""
echo "==> Done: ${APP}"
echo "    Run with:  open \"${APP}\""
echo "    Then grant Full Disk Access + Accessibility in System Settings > Privacy & Security."
