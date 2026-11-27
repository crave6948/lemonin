#!/usr/bin/env bash
set -euo pipefail

# scripts/build_app.sh
# Builds lemonin as a standalone macOS .app bundle (production or isolated --test variant)

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_DIR}"

IS_TEST_BUILD=0

usage() {
    cat <<'EOF'
Usage: ./scripts/build_app.sh [--test]

Builds a standalone macOS .app bundle:
  (default)   dist/Lemonin.app       (com.arako.lemonin, AppIcon.icns)
  --test      dist/Lemonin Test.app  (com.arako.lemonin.test, AppIconTest.icns)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --test) IS_TEST_BUILD=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if [[ ${IS_TEST_BUILD} -eq 1 ]]; then
    APP_NAME="Lemonin Test"
    EXECUTABLE_NAME="LemoninTest"
    BUNDLE_ID="com.arako.lemonin.test"
    ICON_NAME="AppIconTest"
else
    APP_NAME="Lemonin"
    EXECUTABLE_NAME="Lemonin"
    BUNDLE_ID="com.arako.lemonin"
    ICON_NAME="AppIcon"
fi

DIST_DIR="${REPO_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ICON_SRC="${REPO_DIR}/Resources/${ICON_NAME}.icns"

echo "🍋 Building ${APP_NAME} (${BUNDLE_ID}) in release configuration..."
swift build -c release

RELEASE_BIN="$(swift build -c release --show-bin-path)/lemonin"

echo "🍋 Creating macOS Application Bundle at ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

# Copy executable
cp "${RELEASE_BIN}" "${MACOS_DIR}/${EXECUTABLE_NAME}"
chmod +x "${MACOS_DIR}/${EXECUTABLE_NAME}"

# Copy Resources (AppIcon.icns or AppIconTest.icns)
if [[ ! -f "${ICON_SRC}" ]]; then
    echo "🍋 Generating ${ICON_NAME}.icns..."
    if [[ ${IS_TEST_BUILD} -eq 1 ]]; then
        swift "${REPO_DIR}/scripts/generate_icon.swift" --test
    else
        swift "${REPO_DIR}/scripts/generate_icon.swift"
    fi
fi

if [[ -f "${ICON_SRC}" ]]; then
    cp "${ICON_SRC}" "${RESOURCES_DIR}/${ICON_NAME}.icns"
fi

# Copy cwebp binary to Resources/bin/cwebp
CWEBP_SRC="${REPO_DIR}/Resources/bin/cwebp"
if [[ ! -f "${CWEBP_SRC}" ]]; then
    echo "❌ Error: Required standalone cwebp binary not found at ${CWEBP_SRC}." >&2
    exit 1
fi

mkdir -p "${RESOURCES_DIR}/bin"
cp "${CWEBP_SRC}" "${RESOURCES_DIR}/bin/cwebp"
chmod +x "${RESOURCES_DIR}/bin/cwebp"

# Generate Info.plist
cat <<EOF > "${CONTENTS_DIR}/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXECUTABLE_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>${ICON_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSAccessibilityUsageDescription</key>
    <string>${APP_NAME} requires accessibility access to detect when you are dragging files with your trigger keybind held down.</string>
    <key>NSInputMonitoringUsageDescription</key>
    <string>${APP_NAME} uses input monitoring to detect custom multi-key trigger keybinds while dragging files or text.</string>
</dict>
</plist>
EOF

echo "🍋 Signing helper binaries..."
if [[ -d "${RESOURCES_DIR}/bin" ]]; then
    for bin in "${RESOURCES_DIR}/bin"/*; do
        if [[ -f "${bin}" && -x "${bin}" ]]; then
            codesign --force --sign - "${bin}"
        fi
    done
fi

echo "🍋 Signing ${APP_NAME}.app with ad-hoc signature..."
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "🎉 ${APP_NAME}.app successfully created at: ${APP_BUNDLE}"
