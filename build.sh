#!/bin/bash
# Builds build/Sandfall.saver (universal, ad-hoc signed) and build/sandfall-preview.
set -euo pipefail
cd "$(dirname "$0")"

NAME=Sandfall
BUILD=build
SAVER="$BUILD/$NAME.saver"
FRAMEWORKS=(-framework ScreenSaver -framework AppKit)

rm -rf "$BUILD"
mkdir -p "$SAVER/Contents/MacOS" "$SAVER/Contents/Resources"
cp Resources/Info.plist "$SAVER/Contents/Info.plist"

for arch in arm64 x86_64; do
  swiftc -O -wmo -target "$arch-apple-macos14.0" -module-name "$NAME" \
    -emit-library -Xlinker -bundle -o "$BUILD/$NAME-$arch" \
    Sources/*.swift "${FRAMEWORKS[@]}"
done
lipo -create -output "$SAVER/Contents/MacOS/$NAME" "$BUILD/$NAME-arm64" "$BUILD/$NAME-x86_64"
rm "$BUILD/$NAME-arm64" "$BUILD/$NAME-x86_64"
codesign --force --sign - "$SAVER"

swiftc -O -wmo -module-name SandfallPreview -o "$BUILD/sandfall-preview" \
  Sources/*.swift Preview/main.swift "${FRAMEWORKS[@]}"

echo "Built $SAVER and $BUILD/sandfall-preview"
