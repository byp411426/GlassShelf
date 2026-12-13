#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
binary_dir=$(swift build -c release --show-bin-path)
bundle=".build/文件暂存架.app"
contents="$bundle/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" .build/Shelf.iconset
cp "$binary_dir/GlassShelf" "$contents/MacOS/"
cp Resources/Info.plist "$contents/"
install -m 644 .build/checkouts/HotKey/LICENSE "$contents/Resources/LICENSE"
swift Resources/MakeIcon.swift .build/Shelf.iconset
iconutil -c icns .build/Shelf.iconset -o "$contents/Resources/Shelf.icns"
codesign --force --sign - --identifier io.github.byp411426.GlassShelf "$bundle"
