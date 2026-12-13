#!/bin/bash
# AI 컴패니언.app 을 만든다. 사용: ./build.sh [--install]
#   --install : ~/Applications 에 복사하고 실행
set -euo pipefail
cd "$(dirname "$0")"

APP="build/AI 컴패니언.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
  -framework Cocoa -framework Carbon -framework WebKit \
  -o "$APP/Contents/MacOS/AICompanion" main.swift

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.sconlab.aicompanion</string>
  <key>CFBundleName</key><string>AI 컴패니언</string>
  <key>CFBundleDisplayName</key><string>AI 컴패니언</string>
  <key>CFBundleExecutable</key><string>AICompanion</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>AI 서비스의 음성 입력에 마이크를 씁니다.</string>
  <key>NSCameraUsageDescription</key><string>AI 서비스에서 사진을 찍을 때 카메라를 씁니다.</string>
</dict>
</plist>
PLIST

codesign --force --sign - --identifier com.sconlab.aicompanion "$APP"
echo "만듦: $(pwd)/$APP"

if [[ "${1:-}" == "--install" ]]; then
  DEST="$HOME/Applications/AI 컴패니언.app"
  pkill -x AICompanion 2>/dev/null || true
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  open "$DEST"
  echo "설치·실행: $DEST"
fi
