#!/bin/zsh
# Build LakeLava เป็น universal binary (Apple Silicon + Intel) แล้วแพ็กเป็น zip
set -euo pipefail
cd "$(dirname "$0")"

PKG="LakeLava.dynamiclakeplugin"
VERSION=$(/usr/bin/python3 -c 'import json;print(json.load(open("'"$PKG"'/plugin.json"))["version"])')
mkdir -p build

for arch in arm64 x86_64; do
  echo "→ compiling $arch"
  xcrun swiftc -O -swift-version 5 \
    -target "${arch}-apple-macos14.0" \
    Sources/main.swift -o "build/LakeLava-$arch" \
    -framework AppKit -framework CoreAudio -framework Vision -framework ImageIO -framework EventKit -framework ScreenCaptureKit -framework ApplicationServices
done

lipo -create build/LakeLava-arm64 build/LakeLava-x86_64 -output "$PKG/LakeLava"
chmod +x "$PKG/LakeLava"
codesign --force --sign - "$PKG/LakeLava"

rm -f "build/LakeLava-$VERSION.zip"
ditto -c -k --keepParent "$PKG" "build/LakeLava-$VERSION.zip"

echo "✓ $PKG $VERSION พร้อมติดตั้ง  (zip: build/LakeLava-$VERSION.zip)"
