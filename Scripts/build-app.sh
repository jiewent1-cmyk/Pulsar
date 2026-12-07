#!/bin/zsh
# Build Pulsar.app into ./build. Usage: Scripts/build-app.sh [--install] [--open]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
APP="$ROOT/build/Pulsar.app"

if ! swift build -c release --arch arm64 > build.log 2>&1; then
    grep -E "error" build.log | grep -v PlatformPath
    echo "build failed (see build.log)"; exit 1
fi
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Pulsar"
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Pulsar"

ICONSET="$ROOT/build/Pulsar.iconset"
if [[ ! -f "$ROOT/build/Pulsar.icns" || Scripts/make-icon.swift -nt "$ROOT/build/Pulsar.icns" ]]; then
    rm -rf "$ICONSET"
    swiftc -O Scripts/make-icon.swift -o "$ROOT/build/make-icon" 2>&1 | grep -v -E "XCTest|PlatformPath" || true
    "$ROOT/build/make-icon" "$ICONSET"
    iconutil -c icns "$ICONSET" -o "$ROOT/build/Pulsar.icns"
fi
cp "$ROOT/build/Pulsar.icns" "$APP/Contents/Resources/Pulsar.icns"

VERSION=$(git describe --tags --always 2>/dev/null || echo dev)
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Pulsar</string>
    <key>CFBundleDisplayName</key><string>Pulsar</string>
    <key>CFBundleIdentifier</key><string>com.pulsar.monitor</string>
    <key>CFBundleExecutable</key><string>Pulsar</string>
    <key>CFBundleIconFile</key><string>Pulsar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>Pulsar 通过管理员授权执行 purge、刷新 DNS 与调整进程优先级。</string>
    <key>NSLocationWhenInUseUsageDescription</key><string>显示当前 Wi-Fi 网络名称需要定位权限。</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null
echo "built $APP"

if [[ " $* " == *" --install "* ]]; then
    pkill -x Pulsar || true
    rm -rf "$HOME/Applications/Pulsar.app"
    mkdir -p "$HOME/Applications"
    cp -R "$APP" "$HOME/Applications/"
    APP="$HOME/Applications/Pulsar.app"
    echo "installed $APP"
fi
if [[ " $* " == *" --open "* ]]; then
    pkill -x Pulsar || true
    while pgrep -x Pulsar >/dev/null; do sleep 0.2; done
    open "$APP"
fi
