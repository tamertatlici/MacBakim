#!/bin/zsh -f
# MacBakım'ı bu Mac'e kurar (Intel ve Apple Silicon).
# Kullanım: Terminal'de bu klasöre gidip   zsh install.sh
set -e
HERE="${0:A:h}"
DATA="$HOME/Library/Application Support/MacBakim"

echo "MacBakım kurulumu"
echo "Mac: $(sysctl -n machdep.cpu.brand_string 2>/dev/null || uname -m), macOS $(sw_vers -productVersion)"

major=$(sw_vers -productVersion | cut -d. -f1)
if (( major < 13 )); then
  echo "HATA: MacBakım macOS 13 (Ventura) veya daha yenisini ister."
  exit 1
fi

if ! /usr/bin/xcrun --find swiftc >/dev/null 2>&1; then
  echo "Apple Komut Satırı Araçları gerekiyor (ücretsiz, bir kez kurulur)."
  echo "Açılan pencerede 'Yükle'ye basın. Kurulum bitince bu komutu tekrar çalıştırın:  zsh install.sh"
  xcode-select --install 2>/dev/null || true
  exit 1
fi

# Kaynak kodu veri klasörüne kopyala: aylık denetim ve sonraki güncellemeler aynı yerden derler.
mkdir -p "$DATA/src"
if [[ "$HERE" != "$DATA" ]]; then
  /bin/cp -f "$HERE"/src/*.swift "$DATA/src/"
  /bin/cp -f "$HERE/build.sh" "$HERE/VERSION" "$HERE/README.md" "$HERE/CHANGELOG.md" "$DATA/"
fi

# Bu Mac'in kendi mimarisi için derle (Intel'de x86_64, Apple Silicon'da arm64): daha hızlı kurulur.
ARCHS="$(uname -m)" /bin/zsh -f "$DATA/build.sh"

open "$HOME/Applications/MacBakım.app"
echo ""
echo "Tamam. MacBakım açıldı; Masaüstü'nde kısayolu, menü çubuğunda yaprak simgesi var."
echo "macOS bildirim, İndirilenler ve Chrome izinleri sorarsa 'İzin Ver' deyin."
