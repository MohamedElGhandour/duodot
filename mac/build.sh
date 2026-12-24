#!/bin/sh
# Builds Duodot.app: the Rust engine (core/) + the SwiftUI menu bar app (app/).
# Output: mac/build/Duodot.app
set -eu
cd "$(dirname "$0")"

scripts/check-tokens.sh
export MACOSX_DEPLOYMENT_TARGET=14.0  # match LSMinimumSystemVersion, or it only opens on this Mac's macOS
export RUSTFLAGS="--remap-path-prefix=$HOME=/build"  # keep the builder's home folder out of the app
cargo build --release --manifest-path core/Cargo.toml

APP=build/Duodot.app/Contents
rm -rf build/Duodot.app
mkdir -p "$APP/MacOS"

swiftc -target arm64-apple-macos$MACOSX_DEPLOYMENT_TARGET -parse-as-library -O -o "$APP/MacOS/Duodot" app/*.swift
# App icon: scale icon/icon.png to every size, then pack it.
mkdir -p "$APP/Resources" build/icon
SRC=icon/icon.png
SET=build/icon/AppIcon.iconset; rm -rf "$SET"; mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$SRC" --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$SRC" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
rm "$SET/icon_16x16.png" "$SET/icon_32x32.png"  # iconutil leaves a yellow pixel in these two; macOS scales the @2x ones instead
iconutil -c icns -o "$APP/Resources/AppIcon.icns" build/icon/AppIcon.iconset

cp ../LICENSE core/LICENSE-muta "$APP/Resources/"  # MIT: the notices must ship with every copy
cp core/target/release/duodot "$APP/MacOS/duodot-engine"  # not "duodot": macOS names ignore case and it would overwrite Duodot

cat > "$APP/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Duodot</string>
  <key>CFBundleIdentifier</key><string>app.duodot</string>
  <key>CFBundleExecutable</key><string>Duodot</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.3</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

# ponytail: ad-hoc signature, real Developer ID signing when we ship to others.
# The hardened runtime stops other programs from loading code into the app or the engine.
codesign --force --deep --options runtime --sign - build/Duodot.app
echo "built mac/build/Duodot.app"
