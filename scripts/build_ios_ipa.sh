#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RAW_VERSION="${VERSION:-0.2.0}"
VERSION="${RAW_VERSION#v}"
BUILD_NUM="${BUILD_NUMBER:-2}"

BUILD_DIR="$ROOT_DIR/build"
IOS_DIR="$ROOT_DIR/ios"
FRAMEWORKS_DIR="$IOS_DIR/Frameworks"
XCFRAMEWORK_PATH="$FRAMEWORKS_DIR/LexiSnapCore.xcframework"
IOS_BUILD_DIR="$IOS_DIR/build"
HEADERS_STAGE="$IOS_BUILD_DIR/xcframework_headers"
DERIVED_DATA="$IOS_BUILD_DIR/DerivedData"
IPA_STAGE="$IOS_BUILD_DIR/ipa_stage"
IPA_OUTPUT="$BUILD_DIR/LexiSnap-v${VERSION}-ios-unsigned.ipa"

export IPHONEOS_DEPLOYMENT_TARGET=17.0

echo "==> [1/6] Building Rust Core static libraries for iOS (v${VERSION}, build ${BUILD_NUM}, deployment target ${IPHONEOS_DEPLOYMENT_TARGET})..."
cargo build --release --lib --manifest-path "$ROOT_DIR/core/Cargo.toml" --target aarch64-apple-ios

SIM_LIB="$ROOT_DIR/core/target/aarch64-apple-ios-sim/release/liblexisnap_core.a"
INCLUDE_SIM=0
if [[ "${IOS_SKIP_SIM:-0}" != "1" ]] && rustup target list --installed 2>/dev/null | grep -qx "aarch64-apple-ios-sim"; then
    cargo build --release --lib --manifest-path "$ROOT_DIR/core/Cargo.toml" --target aarch64-apple-ios-sim
    INCLUDE_SIM=1
else
    echo "    Note: aarch64-apple-ios-sim target not installed or skipped; creating device-only xcframework."
fi

DEVICE_LIB="$ROOT_DIR/core/target/aarch64-apple-ios/release/liblexisnap_core.a"
if [[ ! -f "$DEVICE_LIB" ]]; then
    echo "Error: iOS device static library missing at $DEVICE_LIB" >&2
    exit 1
fi

echo "==> [2/6] Preparing clean C headers & creating LexiSnapCore.xcframework..."
rm -rf "$HEADERS_STAGE" "$XCFRAMEWORK_PATH"
mkdir -p "$HEADERS_STAGE" "$FRAMEWORKS_DIR"
cp "$ROOT_DIR/core/include/lexisnap_core.h" "$HEADERS_STAGE/lexisnap_core.h"
cat > "$HEADERS_STAGE/module.modulemap" <<'EOF'
module CLexiSnapCore {
    header "lexisnap_core.h"
    export *
}
EOF

XCFRAMEWORK_ARGS=(
    -create-xcframework
    -library "$DEVICE_LIB"
    -headers "$HEADERS_STAGE"
)
if [[ "$INCLUDE_SIM" == "1" && -f "$SIM_LIB" ]]; then
    XCFRAMEWORK_ARGS+=(
        -library "$SIM_LIB"
        -headers "$HEADERS_STAGE"
    )
fi
XCFRAMEWORK_ARGS+=(-output "$XCFRAMEWORK_PATH")

xcodebuild "${XCFRAMEWORK_ARGS[@]}"

if [[ ! -f "$ROOT_DIR/Resources/sample_ecdict.sqlite" ]]; then
    echo "==> [3/6] Generating bundled sample ECDICT SQLite database..."
    python3 "$ROOT_DIR/scripts/build_ecdict.py" --sample --output "$ROOT_DIR/Resources/sample_ecdict.sqlite"
else
    echo "==> [3/6] Using existing Resources/sample_ecdict.sqlite"
fi

echo "==> [4/6] Building LexiSnapIOS (Release, iphoneos, unsigned)..."
rm -rf "$DERIVED_DATA"
xcodebuild \
    -project "$IOS_DIR/LexiSnapIOS.xcodeproj" \
    -scheme LexiSnapIOS \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$DERIVED_DATA" \
    ARCHS=arm64 \
    ONLY_ACTIVE_ARCH=NO \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUM" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_ENTITLEMENTS="" \
    build

APP_BUNDLE="$DERIVED_DATA/Build/Products/Release-iphoneos/LexiSnap.app"
APP_BINARY="$APP_BUNDLE/LexiSnap"
if [[ ! -d "$APP_BUNDLE" || ! -f "$APP_BINARY" ]]; then
    echo "Error: Built iOS app bundle or binary not found at $APP_BUNDLE" >&2
    exit 1
fi

echo "==> [5/6] Verifying arm64 architecture & static linkage..."
ARCH_INFO="$(lipo -info "$APP_BINARY")"
echo "    $ARCH_INFO"
if [[ "$ARCH_INFO" != *"arm64"* ]]; then
    echo "Error: Expected arm64 binary, got: $ARCH_INFO" >&2
    exit 1
fi

OTOOL_OUT="$(otool -L "$APP_BINARY")"
if echo "$OTOOL_OUT" | grep -q "lexisnap_core"; then
    echo "Error: LexiSnap dynamically links lexisnap_core! Expected static link." >&2
    echo "$OTOOL_OUT" >&2
    exit 1
fi
if echo "$OTOOL_OUT" | grep -q "@rpath"; then
    echo "Error: Unexpected @rpath dynamic framework dependency found:" >&2
    echo "$OTOOL_OUT" >&2
    exit 1
fi

echo "==> [6/6] Packaging unsigned IPA: $IPA_OUTPUT ..."
mkdir -p "$BUILD_DIR"
rm -rf "$IPA_STAGE" "$IPA_OUTPUT"
mkdir -p "$IPA_STAGE/Payload"
cp -R "$APP_BUNDLE" "$IPA_STAGE/Payload/LexiSnap.app"
rm -rf "$IPA_STAGE/Payload/LexiSnap.app/_CodeSignature"

(
    cd "$IPA_STAGE"
    zip -qry "$IPA_OUTPUT" Payload -x "*.DS_Store"
)

IPA_SIZE="$(du -sh "$IPA_OUTPUT" | awk '{print $1}')"
IPA_BYTES="$(stat -f%z "$IPA_OUTPUT")"
IPA_SHA256="$(shasum -a 256 "$IPA_OUTPUT" | awk '{print $1}')"

echo ""
echo "==> Done! Built unsigned iOS IPA:"
echo "    Path:    $IPA_OUTPUT"
echo "    Size:    $IPA_SIZE ($IPA_BYTES bytes)"
echo "    SHA-256: $IPA_SHA256"
