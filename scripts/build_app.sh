#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/LexiSnap.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> [1/6] Building Rust Core static library (release)..."
cargo build --release --manifest-path "$ROOT_DIR/core/Cargo.toml"

if [[ ! -f "$ROOT_DIR/Resources/sample_ecdict.sqlite" ]]; then
    echo "==> [2/6] Generating bundled sample ECDICT SQLite database..."
    python3 "$ROOT_DIR/scripts/build_ecdict.py" --sample --output "$ROOT_DIR/Resources/sample_ecdict.sqlite"
else
    echo "==> [2/6] Using existing Resources/sample_ecdict.sqlite"
fi

echo "==> [3/6] Building macOS native Swift executable (release)..."
swift build --package-path "$ROOT_DIR" -c release --product LexiSnapApp

BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c release --show-bin-path)"
EXECUTABLE="$BIN_DIR/LexiSnapApp"
if [[ ! -f "$EXECUTABLE" ]]; then
    echo "Error: Built executable not found at $EXECUTABLE" >&2
    exit 1
fi

echo "==> [4/6] Assembling $APP_BUNDLE ..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/LexiSnapApp"
chmod +x "$MACOS_DIR/LexiSnapApp"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
if [[ -n "${VERSION:-}" ]]; then
    CLEAN_VERSION="${VERSION#v}"
    CLEAN_VERSION="${CLEAN_VERSION#V}"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $CLEAN_VERSION" "$CONTENTS_DIR/Info.plist"
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$CONTENTS_DIR/Info.plist"
fi
cp "$ROOT_DIR/Resources/sample_ecdict.sqlite" "$RESOURCES_DIR/sample_ecdict.sqlite"
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

# Prefer a persistent signing identity so macOS TCC (Accessibility / Screen Recording) grants
# survive across rebuilds. Override via CODESIGN_IDENTITY, or auto-detect a local cert.
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    CODESIGN_ID="$CODESIGN_IDENTITY"
elif security find-identity -v -p codesigning 2>/dev/null | grep -q '"LexiSnap Local Sign"'; then
    CODESIGN_ID="LexiSnap Local Sign"
else
    AUTO_DEV_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $2; exit}')"
    if [[ -n "$AUTO_DEV_ID" ]]; then
        CODESIGN_ID="$AUTO_DEV_ID"
    else
        CODESIGN_ID="-"
    fi
fi

if [[ "$CODESIGN_ID" == "-" ]]; then
    echo "    Note: using ad-hoc codesign (set CODESIGN_IDENTITY or create a 'LexiSnap Local Sign' cert to preserve TCC grants across rebuilds)"
else
    echo "    Signing with persistent identity: $CODESIGN_ID"
fi
codesign --force --deep --sign "$CODESIGN_ID" "$APP_BUNDLE"

echo "==> [5/6] Verifying static linkage of liblexisnap_core.a ..."
if otool -L "$MACOS_DIR/LexiSnapApp" | grep -q "lexisnap_core"; then
    echo "Error: LexiSnapApp dynamically links lexisnap_core! Expected static link to liblexisnap_core.a." >&2
    otool -L "$MACOS_DIR/LexiSnapApp" >&2
    exit 1
fi

echo "==> [6/6] Running bundle smoke test..."
"$MACOS_DIR/LexiSnapApp" --smoke-test

APP_SIZE="$(du -sh "$APP_BUNDLE" | awk '{print $1}')"
echo "==> Done! Built $APP_BUNDLE ($APP_SIZE)"
