#!/bin/zsh -f
# MacBakım: derle, imzala, ~/Applications'a kur, Masaüstü'ne kısayol koy.
#
# Kullanım:
#   zsh build.sh                 Apple Silicon + Intel (evrensel) derler ve kurar
#   ARCHS=x86_64 zsh build.sh    sadece belirtilen mimari için derler (arm64 ya da x86_64)
#   zsh build.sh --dist          kurmadan dist/ klasörüne evrensel zip üretir
set -e
REPO="${0:A:h}"
SRC="$REPO/src"
BUILD="$REPO/build"
DATA="$HOME/Library/Application Support/MacBakim"
VERSION=$(tr -d '[:space:]' < "$REPO/VERSION")
APPNAME="MacBakım"
STAGE="$BUILD/$APPNAME.app"
DEST="$HOME/Applications/$APPNAME.app"
MINOS="13.0"
ARCHS="${ARCHS:-arm64 x86_64}"
DIST=0; [[ "$1" == "--dist" ]] && DIST=1

if ! /usr/bin/xcrun --find swiftc >/dev/null 2>&1; then
  echo "HATA: Apple Komut Satırı Araçları kurulu değil. Önce şunu çalıştırın: xcode-select --install"
  exit 1
fi
SWIFTC=(/usr/bin/xcrun --sdk macosx swiftc)

rm -rf "$BUILD"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources" "$DATA"
/usr/bin/sed -i '' "s/^let APP_VERSION = .*/let APP_VERSION = \"$VERSION\"/" "$SRC/Core.swift"

SLICES=()
for A in ${=ARCHS}; do
  echo "Derleniyor: $A (macOS $MINOS ve üstü)"
  if "${SWIFTC[@]}" -swift-version 5 -O -wmo -parse-as-library -target "$A-apple-macos$MINOS" \
      -framework SwiftUI -framework AppKit -framework UserNotifications -framework IOKit -framework Combine -framework CoreServices \
      "$SRC"/*.swift -o "$BUILD/MacBakim-$A" > "$BUILD/swiftc-$A.log" 2>&1; then
    SLICES+=("$BUILD/MacBakim-$A")
  else
    echo "UYARI: $A derlenemedi:"
    grep -m 8 "error:" "$BUILD/swiftc-$A.log" || tail -n 8 "$BUILD/swiftc-$A.log"
  fi
done
if (( ${#SLICES} == 0 )); then echo "HATA: hiçbir mimari için derlenemedi."; exit 1; fi
/usr/bin/lipo -create "${SLICES[@]}" -output "$STAGE/Contents/MacOS/MacBakim"
echo "Mimariler: $(/usr/bin/lipo -archs "$STAGE/Contents/MacOS/MacBakim")"

cat > "$STAGE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APPNAME</string>
  <key>CFBundleDisplayName</key><string>$APPNAME</string>
  <key>CFBundleIdentifier</key><string>com.tamertatlici.macbakim</string>
  <key>CFBundleExecutable</key><string>MacBakim</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleDevelopmentRegion</key><string>tr</string>
  <key>LSMinimumSystemVersion</key><string>$MINOS</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>MacBakım; Chrome sekme sayısını okumak, Finder ile Çöp Kutusu'nu boşaltmak ve yeniden başlatma penceresini açmak için bu izni kullanır.</string>
</dict>
</plist>
EOF

"$STAGE/Contents/MacOS/MacBakim" --cli make-icon "$BUILD/AppIcon.iconset" || true
/usr/bin/iconutil -c icns "$BUILD/AppIcon.iconset" -o "$STAGE/Contents/Resources/AppIcon.icns" 2>/dev/null || echo "UYARI: simge üretilemedi"

# Sabit yerel imza: macOS izinleri (İndirilenler, Otomasyon vb.) güncellemelerde sıfırlanmasın.
SIGNDIR="$DATA/.signing"
KC="$SIGNDIR/macbakim.keychain-db"
IDENT="MacBakim Local Signing"
if [[ ! -f "$KC" || ! -f "$SIGNDIR/cert.pem" ]]; then
  rm -rf "$SIGNDIR"; mkdir -p "$SIGNDIR"; chmod 700 "$SIGNDIR"
  PW=$(/usr/bin/openssl rand -hex 16); print -r -- "$PW" > "$SIGNDIR/pw"; chmod 600 "$SIGNDIR/pw"
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$IDENT" \
    -keyout "$SIGNDIR/key.pem" -out "$SIGNDIR/cert.pem" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" -addext "basicConstraints=critical,CA:false" >/dev/null 2>&1 || true
  /usr/bin/openssl pkcs12 -export -inkey "$SIGNDIR/key.pem" -in "$SIGNDIR/cert.pem" -out "$SIGNDIR/id.p12" -passout pass:"$PW" >/dev/null 2>&1 || true
  /usr/bin/security create-keychain -p "$PW" "$KC" || true
  /usr/bin/security set-keychain-settings "$KC" || true
  /usr/bin/security import "$SIGNDIR/id.p12" -k "$KC" -P "$PW" -T /usr/bin/codesign >/dev/null 2>&1 || true
  /usr/bin/security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PW" "$KC" >/dev/null 2>&1 || true
  rm -f "$SIGNDIR/key.pem" "$SIGNDIR/id.p12"
fi
PW=$(cat "$SIGNDIR/pw" 2>/dev/null)
HASH=$(/usr/bin/openssl x509 -in "$SIGNDIR/cert.pem" -noout -fingerprint -sha1 2>/dev/null | cut -d= -f2 | tr -d ':')
/usr/bin/security unlock-keychain -p "$PW" "$KC" 2>/dev/null || true
if [[ -n "$HASH" ]] && /usr/bin/codesign --force --deep --keychain "$KC" --sign "$HASH" "$STAGE" 2>"$BUILD/sign.err"; then
  echo "İmza: $IDENT"
else
  /usr/bin/codesign --force --deep --sign - "$STAGE"; echo "İmza: ad-hoc"
fi

if (( DIST )); then
  mkdir -p "$REPO/dist"
  ZIP="$REPO/dist/MacBakim-$VERSION-universal.zip"
  rm -f "$ZIP"
  /usr/bin/ditto -c -k --keepParent "$STAGE" "$ZIP"
  echo "DAĞITIM: $ZIP"
  exit 0
fi

# Çalışan eski sürümü kapat, yenisini kur
/usr/bin/pkill -x MacBakim 2>/dev/null || true
sleep 1
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
/usr/bin/ditto "$STAGE" "$DEST"
/bin/ln -sfn "$DEST" "$HOME/Desktop/$APPNAME"
echo "KURULDU: $DEST ($VERSION)"
