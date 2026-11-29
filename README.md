# MacBakım

Tamer Tatlıcı için yazılmış, CleanMyMac benzeri Mac bakım ve izleme uygulaması.
Apple Silicon (M1/M2/M3...) ve Intel Mac'lerde çalışır. macOS 13 Ventura veya daha yenisi gerekir.
Arayüz dili: Türkçe, English, العربية (Ayarlar > Dil).

> **English:** MacBakım is a Mac maintenance and monitoring app (similar to CleanMyMac) for Apple Silicon and Intel Macs, macOS 13+. Choose English in Settings > Language. To install, run `xcode-select --install` once, download this repo as ZIP, then run `zsh install.sh` inside the folder.
>
> **العربية:** MacBakım تطبيق لصيانة ومراقبة Mac (مشابه لـ CleanMyMac) لأجهزة Apple Silicon وIntel بنظام macOS 13 أو أحدث. اختر العربية من الإعدادات > اللغة. للتثبيت: شغّل `xcode-select --install` مرة واحدة، نزّل هذا المستودع كملف ZIP، ثم شغّل `zsh install.sh` داخل المجلد.

## Ne yapar
- **Canlı izleme:** 20 saniyede bir işlemci, bellek baskısı, takas (swap), disk, Chrome RAM ve sekme sayısı, ısı, pil ve açık kalma süresini ölçer. Menü çubuğunda yaprak simgesi ve işlemci yüzdesi durur; sorun olunca turuncu uyarıya döner.
- **Aşırı yük bildirimleri:** bellek baskısı, yüksek takas, işlemciyi uzun süre yoran uygulama, Chrome'un fazla RAM ya da sekme kullanması, dolan disk, uzun süre yeniden başlatılmama, aşırı ısınma. Intel Mac'lerde ısı nedeniyle işlemcinin frenlenmesini de yakalar.
- **Temizlik:** kurulum dosyaları, açılmış kopyası duran zip'ler, büyük önbellekler, büyük ve eski dosyalar. Hiçbir şeyi silmez, Çöp Kutusu'na taşır.
- **Uygulama Güncellemeleri:** yüklü uygulamaların güncel olup olmadığını gösterir. **Tümünü Güncelle** tek tıkla çalışır:
  - Üreticiden güncellenen (Sparkle) uygulamaları indirir, imzasını ve geliştiricisini doğrular, eski sürümü Çöp Kutusu'na taşıyıp yenisini kurar.
  - App Store uygulamaları için App Store'un Güncellemeler sayfasını açar.
  - Chrome için Chrome'un kendi güncellemesini başlatır.
  - macOS güncellemesi varsa Yazılım Güncelleme'yi açar.
  - Her gün arka planda kontrol eder, güncelleme varsa bildirim gönderir.
- **Unutulan uygulamalar:** 90 gündür açılmamış uygulamaları boyutuyla listeler.
- **Açılış servisleri:** arka planda çalışan üçüncü taraf servisleri tek tıkla kapatıp geri açar.
- **Özel görevler:** Microsoft 365'i tamamen kaldırma, Adobe Acrobat otomatik güncellemesini durdurma veya geri açma, Chrome Bellek Tasarrufu, macOS güncellemesi, yeniden başlatma.
- **Bekçilik:** yeni bir arka plan servisi kurulursa, Microsoft veya Adobe güncelleyicisi geri gelirse haber verir.
- **Dil:** Türkçe, İngilizce ve Arapça. Arapça'da arayüz sağdan sola döner.

## Yeni bir Mac'e kurulum (Intel MacBook Air dahil)
1. **Komut Satırı Araçları** (bir kez, ücretsiz): Terminal'i açın ve şunu yazın, açılan pencerede **Yükle**'ye basın:
   ```
   xcode-select --install
   ```
2. **Kodu indirin:** Mac'te tarayıcıda GitHub'a giriş yapın, bu depoda **Code > Download ZIP**'e basın. İndirilenler'de `MacBakim-main` klasörü oluşur.
3. **Kurun:** Terminal'de:
   ```
   cd ~/Downloads/MacBakim-main
   zsh install.sh
   ```
   Kurulum o Mac'in mimarisine (Intel'de x86_64) göre derler, uygulamayı `~/Applications/MacBakım.app` olarak kurar, Masaüstü'ne kısayol koyar ve açar.
4. macOS bildirim, İndirilenler klasörü ve Chrome için izin sorarsa **İzin Ver** deyin.

Güncellemek için aynı adımları yeni ZIP ile tekrarlayın. Ayarlarınız ve geçmişiniz korunur.

## Derleme seçenekleri
- `zsh build.sh` Apple Silicon ve Intel için evrensel derler ve kurar.
- `ARCHS=x86_64 zsh build.sh` sadece Intel için derler.
- `zsh build.sh --dist` kurmadan `dist/MacBakim-<sürüm>-universal.zip` üretir (başka Mac'e kopyalamak için).

Not: GitHub'dan indirilen hazır bir uygulamayı ilk açışta macOS "geliştirici doğrulanamadı" diyebilir. Kaynak koddan `install.sh` ile kurunca bu uyarı çıkmaz.

## Nerede ne var
- Uygulama: `~/Applications/MacBakım.app` (Masaüstü'nde `MacBakım` kısayolu)
- Mac açılınca başlatma: `~/Library/LaunchAgents/com.tamertatlici.macbakim.plist` (`--background` ile sadece menü çubuğu)
- Veri ve çalışma kopyası: `~/Library/Application Support/MacBakim/`
  - `src/`, `build.sh`, `VERSION`: bu Mac'te derlenen kaynak
  - `config.json`: uyarı eşikleri, `state.json`: durum
  - `alerts.log`: uyarı geçmişi, `actions.log`: yapılan işlemler, `reports/`: aylık raporlar
  - `.signing/`: bu Mac'e özel yerel imza (izinlerin güncellemelerde sıfırlanmaması için)

## Komut satırı
`~/Applications/MacBakım.app/Contents/MacOS/MacBakim --cli <komut>`
- `report [--updates]` sağlık raporu (reports/ klasörüne de yazar)
- `status`, `warnings`, `alerts [n]`, `app-updates`, `chrome`, `adobe-status`, `ms-plan`, `version`

## Kaldırma
```
launchctl bootout gui/$(id -u)/com.tamertatlici.macbakim 2>/dev/null
pkill -x MacBakim
rm -rf ~/Applications/MacBakım.app ~/Desktop/MacBakım ~/Library/LaunchAgents/com.tamertatlici.macbakim.plist
security delete-keychain ~/Library/Application\ Support/MacBakim/.signing/macbakim.keychain-db
```
İsterseniz veri klasörünü de silebilirsiniz: `~/Library/Application Support/MacBakim`

## Güvenlik kuralları
- Hiçbir şey kalıcı silinmez; Çöp Kutusu'na taşınır.
- Yönetici gereken işler yalnızca kullanıcı uygulamada düğmeye basınca, macOS'un kendi şifre penceresiyle yapılır.
- Uygulama güncellemeleri kurulmadan önce Apple imzası, notarization ve geliştirici kimliği eşleşmesi doğrulanır; biri tutmazsa güncelleme iptal edilir.

## Geliştirici notları
- Sadece Apple Command Line Tools ile derlenir (Xcode gerekmez). Bu yüzden SwiftUI `@State` makrosu kullanılmaz; ekran durumları `ObservableObject` modellerinde (Screens.swift) tutulur. `-swift-version 5` ile derlenir.
- Çeviriler: metinler kodda Türkçe anahtar olarak `t("...")` ile yazılır, karşılıkları `tools/translations.py` içindedir. Değişiklikten sonra `python3 tools/gen_i18n.py` çalıştırın; eksik çeviri varsa durur ve `src/I18n.swift`'i yeniden üretir.
- Kaynak dosyalar: I18n (diller ve çeviri tablosu), Core (yollar, ayarlar, kabuk, bildirim), Metrics (ölçümler), Tools (temizlik, uygulamalar, açılış, Microsoft, Adobe), AppUpdates (güncelleme denetimi ve kurulum), Monitor (izleme, uyarılar, sağlık raporu), Views ve Screens (arayüz), App (uygulama ve komut satırı).
