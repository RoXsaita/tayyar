#!/bin/zsh
# Builds Tayyar.app. "./build.sh install" also copies it to ~/Applications.
# Signed with the stable local identity, so macOS keeps the permissions across rebuilds.
set -e
cd "${0:A:h}"
A="${TAYYAR_OUT:-$HOME/Library/Caches/tayyar-build}/Tayyar.app"; rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
clang -c -O2 -fobjc-arc -fobjc-arc-exceptions Sources/Catch.m -o "$A/../Catch.o"
swiftc -O -swift-version 5 -enable-bare-slash-regex Sources/*.swift -import-objc-header Sources/Catch.h "$A/../Catch.o" -o "$A/Contents/MacOS/Tayyar"
cp -R Resources/AppIcon.icns Resources/fonts "$A/Contents/Resources/"
cat > "$A/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>ai.suheil.tayyar</string><key>CFBundleName</key><string>Tayyar</string>
<key>CFBundleExecutable</key><string>Tayyar</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>3.6.1</string><key>LSUIElement</key><true/><key>CFBundleIconFile</key><string>AppIcon</string>
<key>NSAppleEventsUsageDescription</key><string>Tayyar changes the sound volume when you ask for it.</string>
<key>LSMinimumSystemVersion</key><string>26.0</string><key>NSHighResolutionCapable</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Tayyar listens while you hold the talk key, to hear what you want done.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Tayyar turns your voice into text so Claude can act on it.</string>
</dict></plist>
P
# The second listener: Whisper (MIT licence) with its libraries, all inside the app, so an update of Homebrew cannot break it.
H=/opt/homebrew; F="$A/Contents/Frameworks"; mkdir -p "$A/Contents/Helpers" "$F/ggml"
clang -O2 Ears/ears.c -I$H/include -L$H/lib -lwhisper -lggml -lggml-base -Wl,-rpath,@executable_path/../Frameworks -o "$A/Contents/Helpers/ears"
cp $H/opt/whisper-cpp/lib/libwhisper.1.dylib $H/opt/ggml/lib/libggml.0.dylib $H/opt/ggml/lib/libggml-base.0.dylib $H/opt/libomp/lib/libomp.dylib "$F/"; cp $H/opt/ggml/libexec/*.so "$F/ggml/"; chmod -R u+w "$F"
cat $H/opt/whisper-cpp/LICENSE > "$A/Contents/Resources/LICENSE-whisper.txt"
for f in "$A/Contents/Helpers/ears" "$F"/*.dylib "$F"/ggml/*.so; do
  otool -L "$f" | awk '/homebrew|@rpath|@loader_path/{print $1}' | grep -v ':$' | sort -u | while read -r d; do install_name_tool -change "$d" "@rpath/${d:t}" "$f" 2>/dev/null; done
  [[ "$f" == *.dylib ]] && install_name_tool -id "@rpath/${f:t}" "$f" 2>/dev/null
  install_name_tool -add_rpath @loader_path/.. "$f" 2>/dev/null || true; [[ "$f" == *.dylib ]] && install_name_tool -add_rpath @loader_path "$f" 2>/dev/null || true
done
xattr -cr "$A"
ID="rl2 Local Code Signing"
S=-; security find-identity -v -p codesigning 2>/dev/null | grep -q "$ID" && S="$ID"
for f in "$F"/ggml/*.so "$F"/*.dylib "$A/Contents/Helpers/ears"; do codesign --force --sign "$S" "$f" 2>/dev/null; done
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$ID"; then
  codesign --force --sign "$ID" --identifier ai.suheil.tayyar "$A"
else
  codesign --force --sign - --identifier ai.suheil.tayyar "$A"; echo "warning: ad-hoc signature, permissions reset on each build"
fi
echo "built $A"
[[ "$1" == install ]] || exit 0
D=~/Applications/Tayyar.app
pkill -x Tayyar 2>/dev/null || true
rm -rf "$D"; cp -R "$A" "$D"
echo "installed $D"
