#!/bin/zsh
# Baut Bypass.app neben diesem Skript – oder an den als Argument genannten Ort (z. B. zum Testen, während Bypass läuft).
# Umgebung: MACOS_ZIEL (Mindest-macOS, Standard 15.4 = LSMinimumSystemVersion), VERSION (Standard 1.1), BUILD (Standard Datum yyyymmddHHMM)
set -e
cd "${0:A:h}"
APP=${1:-Bypass.app}
rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources $APP/Contents/Frameworks $APP/Contents/Resources/Lizenzen
cp logo/Bypass.icns $APP/Contents/Resources/Bypass.icns
# Raster-Look: gerasterte Pixel-Grafiken (Sprite-Streifen, Haufen)
ditto grafik $APP/Contents/Resources/grafik
# PlayStation Remote Play: libchiaki (chiaki-ng v1.10.1, AGPL-3.0) + eigene C-Schicht, alles statisch gelinkt
# Voraussetzungen (Homebrew-Pakete, fernspiel/build, WebRTC.framework) legt scripts/bootstrap.sh an.
F=fernspiel/build
B=$(brew --prefix)
FERN=($F/libpr.a $F/lib/libchiaki.a $F/third-party/curl/lib/libcurl.a $F/third-party/libjerasure.a $F/third-party/libgf_complete.a \
  $F/third-party/nanopb/libprotobuf-nanopb.a $B/opt/opus/lib/libopus.a $B/opt/json-c/lib/libjson-c.a $B/opt/miniupnpc/lib/libminiupnpc.a \
  $B/opt/libevent/lib/libevent.a $B/opt/libevent/lib/libevent_pthreads.a $B/opt/openssl@3/lib/libssl.a $B/opt/openssl@3/lib/libcrypto.a)
# Mindest-macOS: muss zu LSMinimumSystemVersion unten passen (sonst startet die App auf 15.x nicht, obwohl sie es verspricht)
MACOS_ZIEL=${MACOS_ZIEL:-15.4}
ZIEL=(-target arm64-apple-macos$MACOS_ZIEL)
VERSION=${VERSION:-1.1}
BUILD=${BUILD:-$(date +%Y%m%d%H%M)}
swiftc -O -swift-version 5 $ZIEL -framework MetalFX -framework IOSurface -framework VideoToolbox \
  -framework CoreServices -framework SystemConfiguration -framework Security -framework GameController -framework CoreHaptics -framework WebKit -framework IOUSBHost \
  -F fernspiel/webrtc/mac -framework WebRTC -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -import-objc-header bruecke.h -lc++ -lz -lresolv \
  main.swift bildbruecke.swift zuspieler.swift tonweg.swift usbton.swift metalbild.swift zwischenbild.swift zwischenbild2.swift appleZwischen.swift appletakt.swift hochskalieren.swift stil.swift bausteine.swift overlay.swift testbild.swift karte10.swift fernspiel.swift glas.swift raster.swift fensterknoepfe.swift glasmenue.swift glasstart.swift intro.swift vorschau.swift kartentest.swift xbox.swift xboxdekoder.swift einstellungen.swift statusbilder.swift aufnahmevideo.swift mikrofon.swift controllermenue.swift einrichtung.swift erststart.swift \
  $FERN \
  -o $APP/Contents/MacOS/Bypass
# WebRTC (Google, BSD) für Xbox Remote Play – nur arm64, eigene Ad-hoc-Signatur
ditto fernspiel/webrtc/mac/WebRTC.framework $APP/Contents/Frameworks/WebRTC.framework
codesign --force --sign - $APP/Contents/Frameworks/WebRTC.framework
# Lizenzen: Bypass selbst (LICENSE, NOTICE.md, THIRD_PARTY_NOTICES.md, licenses/) + Originaltexte von WebRTC und chiaki-ng.
# Fehlt eine Datei, bricht der Bau ab (keine App ohne Lizenztexte).
L=$APP/Contents/Resources/Lizenzen
for f in LICENSE NOTICE.md THIRD_PARTY_NOTICES.md licenses fernspiel/webrtc/entpackt/WebRTC.xcframework/LICENSE fernspiel/chiaki-ng/COPYING; do
  [[ -e $f ]] || { echo "Fehlt: $f (Lizenztexte) – Bau abgebrochen" >&2; exit 1; }
done
cp LICENSE NOTICE.md THIRD_PARTY_NOTICES.md $L/
ditto licenses $L/licenses
cp fernspiel/webrtc/entpackt/WebRTC.xcframework/LICENSE $L/WebRTC-LICENSE
cp fernspiel/chiaki-ng/LICENSES/*.txt $L/
cp fernspiel/chiaki-ng/COPYING $L/chiaki-ng-COPYING
# Ladeschutz-Helfer: abgeschaltet (Kernel-Panik in IOHIDFamily, 24.11.)
cat > $APP/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Bypass</string>
  <key>CFBundleDisplayName</key><string>Bypass</string>
  <key>CFBundleIdentifier</key><string>local.zockfenster</string>
  <key>CFBundleExecutable</key><string>Bypass</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>$MACOS_ZIEL</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 bypassmac and Bypass contributors – AGPL-3.0 – Source: https://github.com/bypassmac/bypass</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleIconFile</key><string>Bypass</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.action-games</string>
  <key>LSSupportsGameMode</key><true/>
  <key>NSCameraUsageDescription</key><string>Bypass shows the picture from your capture card.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Bypass finds your PlayStation on your home network and streams from it (Remote Play).</string>
  <key>NSMicrophoneUsageDescription</key><string>Bypass plays your capture card’s audio and, if you want, sends your microphone to the console (Remote Play).</string>
</dict></plist>
EOF
# feste Anforderung (nur die Kennung): macOS fragt nach einem Neubau nicht jedes Mal wieder nach Kamera/Mikrofon
codesign --force --sign - -r='designated => identifier "local.zockfenster"' --entitlements /dev/stdin $APP <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.device.camera</key><true/>
  <key>com.apple.security.device.audio-input</key><true/>
</dict></plist>
EOF
echo "Fertig: $APP (Version $VERSION, Build $BUILD, ab macOS $MACOS_ZIEL)"
