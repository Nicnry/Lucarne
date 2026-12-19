#!/bin/zsh
# Compile Lucarne et assemble dist/Lucarne.app
set -euo pipefail
cd "${0:A:h}"
[[ -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export PATH="$HOME/.cargo/bin:$PATH" MACOSX_DEPLOYMENT_TARGET=15.0
(cd core && cargo build --release --locked)
xcrun swift build -c release
bin="$(xcrun swift build -c release --show-bin-path)/Lucarne"
app=dist/Lucarne.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# Le nom dépend du dessin : sans cela, macOS garde l'ancienne icône en cache.
icon="Lucarne-$(md5 -q icon/Lucarne.icns | cut -c1-8)"
cp icon/Lucarne.icns "$app/Contents/Resources/$icon.icns"
cp "$bin" "$app/Contents/MacOS/Lucarne"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.lucarne.app</string>
<key>CFBundleName</key><string>Lucarne</string>
<key>CFBundleExecutable</key><string>Lucarne</string>
<key>CFBundleIconFile</key><string>Lucarne</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.8.1</string>
<key>CFBundleVersion</key><string>5</string>
<key>CFBundleDevelopmentRegion</key><string>fr</string>
<key>CFBundleLocalizations</key><array><string>fr</string></array>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>LSUIElement</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Pour basculer le mode sombre, vider la corbeille, redémarrer ou éteindre, à ta demande.</string>
</dict></plist>
P
plutil -replace CFBundleIconFile -string "$icon" "$app/Contents/Info.plist"
./sign.sh "$app"
echo "→ $PWD/$app"
