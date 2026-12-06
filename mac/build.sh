#!/bin/sh
# Builds Wasl.app: the Rust engine (core/) + the SwiftUI menu bar app (app/).
# Output: mac/build/Wasl.app
set -eu
cd "$(dirname "$0")"

scripts/check-tokens.sh
cargo build --release --manifest-path core/Cargo.toml

APP=build/Wasl.app/Contents
rm -rf build/Wasl.app
mkdir -p "$APP/MacOS"

swiftc -parse-as-library -O -o "$APP/MacOS/Wasl" app/*.swift
cp core/target/release/wasl "$APP/MacOS/wasl-engine"  # not "wasl": macOS names ignore case and it would overwrite Wasl

cat > "$APP/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Wasl</string>
  <key>CFBundleIdentifier</key><string>app.wasl</string>
  <key>CFBundleExecutable</key><string>Wasl</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

# ponytail: ad-hoc signature, real Developer ID signing when we ship to others.
codesign --force --deep --sign - build/Wasl.app
echo "built mac/build/Wasl.app"
