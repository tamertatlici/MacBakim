# Değişiklikler

## 1.2.1 (2026-11-30)
- Düzeltme: Google Chrome güncel olduğu halde "güncelleme var" görünüyordu. Google yeni sürümü önce kullanıcıların
  küçük bir kısmına dağıttığı için MacBakım henüz kimseye verilmeyen sürümü "en son" sanıyordu. Artık yalnızca şu an
  dağıtılan sürümlere bakılıyor; Chrome kendi Hakkında sayfasında "güncel" diyorsa MacBakım da güncel diyor.
- Düzeltme: Aynı uygulamanın birden fazla kopyası varsa (ör. "Google Chrome 2.app") güncellemeler listesinde en yeni
  sürümlü kopya gösteriliyor.

## 1.2.0 (2026-11-29)
- Dil seçeneği: Ayarlar > Dil bölümünden Türkçe, English ve العربية seçilebilir. Arayüz, uyarılar, bildirimler,
  sağlık raporu ve yönetici onay pencereleri seçilen dilde görünür. Arapça seçilince arayüz sağdan sola döner.
- İlk kurulumda dil, Mac'in sistem diline göre seçilir (Türkçe, Arapça, diğerleri için İngilizce).
- Çeviriler tools/translations.py dosyasında; `python3 tools/gen_i18n.py` eksik çeviri varsa uyarır ve src/I18n.swift'i üretir.
- Komut satırında `MACBAKIM_LANG=en` gibi bir değişkenle dil seçilebilir.

## 1.1.0 (2026-11-29)
- Intel Mac desteği: evrensel derleme (Apple Silicon + Intel), macOS 13 Ventura ve üstü.
- Intel'e özel ısı uyarısı: kernel_task uzun süre yüksekse "Mac ısındığı için yavaşlıyor" bildirimi.
- Takas ve Chrome RAM sınırları ilk kurulumda Mac'in RAM'ine göre ayarlanır (8 GB'ta 2 GB, 16 GB'ta 4 GB).
- Yeni bölüm: Uygulama Güncellemeleri. App Store, üretici (Sparkle) ve Chrome uygulamalarının güncel olup olmadığını
  gösterir. Tümünü Güncelle tek tıkla çalışır: üretici güncellemelerini indirip imzasını ve geliştiricisini doğrulayarak
  kurar, App Store ve Chrome için kendi güncelleme sayfalarını açar. Günde bir arka planda kontrol edip bildirim gönderir.
- Ayarlar kaydı SwiftUI onChange yerine Combine ile (eski macOS sürümleriyle uyum).
- build.sh depo klasöründen çalışır, `--dist` ile hazır zip üretir; yeni install.sh tek komutla kurar.
- Komut satırına `app-updates` eklendi.

## 1.0.0 (2026-11-27)
- İlk sürüm: canlı izleme, aşırı yük bildirimleri, temizlik, unutulan uygulamalar, açılış servisleri,
  Microsoft 365 kaldırma, Adobe güncelleyici durdurma, Chrome, macOS güncellemesi, aylık rapor, komut satırı.
