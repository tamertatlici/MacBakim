import Foundation
import AppKit

// MARK: - Yüklü uygulamaların güncellik denetimi ve tek tık güncelleme
//
// Kaynaklar:
//  - App Store uygulamaları: Apple'ın herkese açık sürüm servisi (itunes.apple.com/lookup). Güncelleme App Store'da yapılır.
//  - Sparkle kullanan uygulamalar (Info.plist'te SUFeedURL): üreticinin güncelleme akışı okunur. Güncelleme MacBakım
//    tarafından indirilir, imzası ve geliştiricisi doğrulanır, eski sürüm Çöp Kutusu'na taşınıp yenisi kurulur.
//  - Google Chrome: Google'ın resmi sürüm servisi. Chrome kendini günceller, Hakkında sayfası açılınca güncelleme başlar.
//  - Kendi kendini güncelleyenler (Squirrel, ör. Claude, Slack): açıldıklarında güncellenir.

enum UpdSource: String {
    case appStore = "App Store"
    case sparkle = "Üretici"
    case chrome = "Google"
    case selfUpdating = "Kendini günceller"
    case paused = "Güncelleme kapalı"
    case unknown = "Desteklenmiyor"
}

struct AppUpdate: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let bundleID: String
    let installed: String
    let installedBuild: String
    let source: UpdSource
    let feedURL: String?
    var latest: String? = nil
    var latestBuild: String? = nil
    var downloadURL: URL? = nil
    var note: String = ""
    var hasUpdate: Bool = false
}

final class Ref<T> {
    var value: T
    init(_ v: T) { value = v }
}

enum Net {
    static func get(_ url: URL, timeout: TimeInterval = 15) -> Data? {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("MacBakim/\(APP_VERSION)", forHTTPHeaderField: "User-Agent")
        let box = Ref<Data?>(nil)
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { d, r, _ in
            if let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode) { box.value = d }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 5)
        return box.value
    }

    static func download(_ url: URL, to dest: URL) -> Bool {
        let box = Ref<Bool>(false)
        let sem = DispatchSemaphore(value: 0)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        req.setValue("MacBakim/\(APP_VERSION)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.downloadTask(with: req) { tmp, r, _ in
            if let tmp = tmp, let h = r as? HTTPURLResponse, (200..<300).contains(h.statusCode) {
                try? FileManager.default.removeItem(at: dest)
                box.value = (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 1800)
        return box.value
    }
}

enum Ver {
    static func parts(_ s: String) -> [Int] {
        s.split(whereSeparator: { !("0"..."9").contains($0) }).compactMap { Int($0) }
    }
    /// a, b'den yeni mi? (1.10.2 > 1.9.9)
    static func newer(_ a: String, than b: String) -> Bool {
        let x = parts(a), y = parts(b)
        if x.isEmpty || y.isEmpty { return false }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0
            let q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}

enum Appcast {
    struct Item {
        let build: String
        let short: String?
        let url: URL?
        var key: String { build.isEmpty ? (short ?? "") : build }
    }

    static func attr(_ name: String, in s: String) -> String? {
        let pattern = "(?<![\\w:])" + NSRegularExpression.escapedPattern(for: name) + "\\s*=\\s*[\"']([^\"']+)[\"']"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    static func element(_ name: String, in s: String) -> String? {
        let pattern = "<" + NSRegularExpression.escapedPattern(for: name) + "[^>]*>\\s*([^<]+?)\\s*</"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    /// Kararlı kanaldaki ve bu macOS'ta çalışan en yeni sürüm.
    static func best(_ xml: String) -> Item? {
        let osv = ProcessInfo.processInfo.operatingSystemVersion
        let os = "\(osv.majorVersion).\(osv.minorVersion).\(osv.patchVersion)"
        var items: [Item] = []
        for chunk in xml.components(separatedBy: "<item").dropFirst() {
            let body = chunk.components(separatedBy: "</item>").first ?? chunk
            if body.contains("<sparkle:channel") { continue }
            if let minOS = element("sparkle:minimumSystemVersion", in: body), Ver.newer(minOS, than: os) { continue }
            guard let r = body.range(of: "<enclosure") else { continue }
            let enc = String(body[r.lowerBound...].prefix(while: { $0 != ">" }))
            let build = attr("sparkle:version", in: enc) ?? element("sparkle:version", in: body) ?? ""
            let short = attr("sparkle:shortVersionString", in: enc) ?? element("sparkle:shortVersionString", in: body)
            let url = attr("url", in: enc).flatMap { URL(string: $0.replacingOccurrences(of: "&amp;", with: "&")) }
            if build.isEmpty && short == nil { continue }
            items.append(Item(build: build, short: short, url: url))
        }
        return items.max { a, b in Ver.newer(b.key, than: a.key) }
    }
}

enum AppUpdates {
    static func scan() -> [AppUpdate] {
        let fm = FileManager.default
        let st = Store.read()
        var list: [AppUpdate] = []
        var seen: [String: Int] = [:]   // bundleID -> list içindeki yeri
        for d in [URL(fileURLWithPath: "/Applications"), Paths.h("Applications")] {
            for a in AppScanner.bundles(in: d) {
                guard let b = Bundle(url: a), let bid = b.bundleIdentifier, bid != BUNDLE_ID else { continue }
                let info = b.infoDictionary ?? [:]
                let isMAS = fm.fileExists(atPath: a.appendingPathComponent("Contents/_MASReceipt/receipt").path)
                if bid.hasPrefix("com.apple.") && !isMAS { continue }   // Safari vb. macOS ile güncellenir
                let ver = (info["CFBundleShortVersionString"] as? String) ?? "?"
                // Aynı uygulamanın birden fazla kopyası varsa (ör. "Google Chrome 2.app" ve eski "Google Chrome.app")
                // en yeni sürümlü kopya gösterilir; eski kopya yüzünden yanlış "güncelleme var" çıkmaz.
                if let i = seen[bid], !Ver.newer(ver, than: list[i].installed) { continue }
                let build = (info["CFBundleVersion"] as? String) ?? ver
                let feed = info["SUFeedURL"] as? String
                var src = UpdSource.unknown
                if isMAS { src = .appStore }
                else if bid == ChromeInfo.bundle { src = .chrome }
                else if feed != nil { src = .sparkle }
                else if fm.fileExists(atPath: a.appendingPathComponent("Contents/Frameworks/Squirrel.framework").path)
                            || fm.fileExists(atPath: a.appendingPathComponent("Contents/Frameworks/Sparkle.framework").path) { src = .selfUpdating }
                if bid.hasPrefix("com.adobe.") && st.adobeDisabledAt != nil { src = .paused }
                let item = AppUpdate(url: a, name: a.deletingPathExtension().lastPathComponent, bundleID: bid,
                                     installed: ver, installedBuild: build, source: src, feedURL: feed)
                if let i = seen[bid] { list[i] = item } else { seen[bid] = list.count; list.append(item) }
            }
        }
        let results = Ref<[AppUpdate]>(list)
        let lock = NSLock()
        let input = list
        DispatchQueue.concurrentPerform(iterations: input.count) { i in
            let r = check(input[i])
            lock.lock(); results.value[i] = r; lock.unlock()
        }
        let out = results.value.sorted { ($0.hasUpdate ? 0 : 1, $0.name.lowercased()) < ($1.hasUpdate ? 0 : 1, $1.name.lowercased()) }
        let pending = out.filter { $0.hasUpdate }.map { $0.name }
        Store.update { $0.lastAppUpdateCheck = Date(); $0.appUpdatesPending = pending }
        return out
    }

    static func check(_ app: AppUpdate) -> AppUpdate {
        var a = app
        switch a.source {
        case .appStore:
            let country = (Locale.current.region?.identifier ?? "CA").lowercased()
            func lookup(_ q: String) -> String? {
                guard let u = URL(string: "https://itunes.apple.com/lookup?bundleId=\(a.bundleID)\(q)"),
                      let d = Net.get(u),
                      let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      let r = (j["results"] as? [[String: Any]])?.first else { return nil }
                return r["version"] as? String
            }
            guard let v = lookup("&country=\(country)") ?? lookup("&country=us&entity=macSoftware") else {
                a.note = "App Store'da sürüm bilgisi bulunamadı"
                return a
            }
            a.latest = v
            a.hasUpdate = Ver.newer(v, than: a.installed)
            a.note = a.hasUpdate ? "App Store'dan güncellenir" : "Güncel"
        case .chrome:
            // Google yeni sürümleri kademeli dağıtır: en yeni sürüm önce kullanıcıların küçük bir kısmına (hatta %0'ına)
            // gider. Bu yüzden listedeki en yüksek sürüme değil, şu an gerçekten dağıtılan sürümlere bakılır
            // (bitmemiş ve payı > 0 olanlar). Mac'teki sürüm bunların en eskisinden de eskiyse güncelleme vardır;
            // değilse Chrome'un kendi "Chrome güncel" sonucuyla aynı şekilde güncel sayılır.
            guard let u = URL(string: "https://versionhistory.googleapis.com/v1/chrome/platforms/mac/channels/stable/versions/all/releases?filter=endtime=none"),
                  let d = Net.get(u),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let rels = j["releases"] as? [[String: Any]] else {
                a.note = "Üreticinin güncelleme kaynağına ulaşılamadı"
                return a
            }
            let live: [(v: String, f: Double)] = rels.compactMap { r in
                guard let v = r["version"] as? String else { return nil }
                let f = (r["fraction"] as? NSNumber)?.doubleValue ?? 0
                return f > 0 ? (v, f) : nil
            }
            guard let oldest = live.min(by: { Ver.newer($1.v, than: $0.v) }),
                  let main = live.max(by: { $0.f != $1.f ? $0.f < $1.f : Ver.newer($1.v, than: $0.v) }) else {
                a.note = "Üreticinin güncelleme kaynağına ulaşılamadı"
                return a
            }
            a.hasUpdate = Ver.newer(oldest.v, than: a.installed)
            a.latest = a.hasUpdate ? main.v : a.installed
            a.note = a.hasUpdate ? "Chrome'un Hakkında sayfası açılınca güncellenir" : "Güncel, kendini günceller"
        case .sparkle:
            guard let feed = a.feedURL, let fu = URL(string: feed), let d = Net.get(fu),
                  let xml = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1),
                  let best = Appcast.best(xml) else {
                a.note = "Üreticinin güncelleme kaynağına ulaşılamadı"
                return a
            }
            a.latest = best.short ?? best.build
            a.latestBuild = best.build
            a.downloadURL = best.url
            if !best.build.isEmpty { a.hasUpdate = Ver.newer(best.build, than: a.installedBuild) }
            else if let s = best.short { a.hasUpdate = Ver.newer(s, than: a.installed) }
            a.note = a.hasUpdate ? (best.url != nil ? "Tek tıkla güncellenebilir" : "Uygulama içinden güncellenir") : "Güncel"
        case .selfUpdating:
            a.note = "Açıldığında kendini günceller"
        case .paused:
            a.note = "Güncelleme sizin isteğinizle kapalı"
        case .unknown:
            a.note = "Bu uygulamanın sürüm kontrolü desteklenmiyor"
        }
        return a
    }

    /// Tek uygulamayı günceller; kullanıcıya gösterilecek sonucu döner.
    static func update(_ a: AppUpdate) -> String {
        switch a.source {
        case .appStore:
            DispatchQueue.main.async { Actions.openAppStoreUpdates() }
            return t("App Store güncellemeler sayfası açıldı, orada Güncelle'ye basın")
        case .chrome:
            DispatchQueue.main.async { ChromeInfo.openPage("chrome://settings/help") }
            return t("Chrome güncellemeyi başlattı, bitince Yeniden Başlat'a basın")
        case .sparkle:
            guard let dl = a.downloadURL else {
                DispatchQueue.main.async { NSWorkspace.shared.open(a.url) }
                return t("Uygulama açıldı, kendi menüsünden güncelleyin")
            }
            return SparkleInstaller.install(a, from: dl)
        default:
            DispatchQueue.main.async { NSWorkspace.shared.open(a.url) }
            return t("Uygulama açıldı")
        }
    }
}

// MARK: - Sparkle uygulamalarını güvenli kurma
enum SparkleInstaller {
    static func teamID(_ app: URL) -> String? {
        let out = Shell.exec("/usr/bin/codesign", ["-dv", "--verbose=2", app.path]).out
        for l in out.split(separator: "\n") where l.hasPrefix("TeamIdentifier=") {
            let t = String(l.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
            return (t.isEmpty || t == "not set") ? nil : t
        }
        return nil
    }

    static func findApp(in dir: URL, bundleID: String) -> URL? {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        for case let u as URL in en where u.pathExtension == "app" {
            if Bundle(url: u)?.bundleIdentifier == bundleID { return u }
        }
        return nil
    }

    static func install(_ a: AppUpdate, from url: URL) -> String {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("macbakim-upd-\(UUID().uuidString)")
        let extract = work.appendingPathComponent("acilan")
        try? fm.createDirectory(at: extract, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // 1) İndir
        let file = work.appendingPathComponent("indirilen")
        guard Net.download(url, to: file) else { return t("İndirilemedi, internet bağlantısını kontrol edin") }

        // 2) Aç (zip, tar veya dmg)
        let kind = Shell.exec("/usr/bin/file", ["-b", file.path]).out.lowercased()
        var mountPoint: String? = nil
        if kind.contains("zip archive") {
            guard Shell.exec("/usr/bin/ditto", ["-x", "-k", file.path, extract.path]).code == 0 else { return t("Arşiv açılamadı") }
        } else if kind.contains("gzip") || kind.contains("bzip2") || kind.contains("xz compressed") || kind.contains("tar archive") {
            guard Shell.exec("/usr/bin/tar", ["-xf", file.path, "-C", extract.path]).code == 0 else { return t("Arşiv açılamadı") }
        } else if kind.contains("xar archive") {
            DispatchQueue.main.async { NSWorkspace.shared.open(a.url) }
            return t("Bu güncelleme kurulum paketi olarak geliyor; uygulama açıldı, kendi menüsünden güncelleyin")
        } else {
            let mp = work.appendingPathComponent("disk").path
            let r = Shell.exec("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mp, file.path])
            guard r.code == 0 else { return t("İndirilen dosya açılamadı") }
            mountPoint = mp
        }
        defer { if let mp = mountPoint { Shell.exec("/usr/bin/hdiutil", ["detach", "-force", mp]) } }

        let searchRoot = mountPoint.map { URL(fileURLWithPath: $0) } ?? extract
        guard let found = findApp(in: searchRoot, bundleID: a.bundleID) else { return t("İndirilen dosyada aynı uygulama bulunamadı") }
        let staged = work.appendingPathComponent(a.url.lastPathComponent)
        guard Shell.exec("/usr/bin/ditto", [found.path, staged.path]).code == 0 else { return t("Yeni sürüm hazırlanamadı") }

        // 3) Güvenlik: imza geçerli mi, aynı geliştirici mi, Apple onaylı mı?
        guard Shell.exec("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path]).code == 0 else {
            return t("İmza doğrulanamadı, güncelleme iptal edildi")
        }
        let oldTeam = teamID(a.url)
        let newTeam = teamID(staged)
        if let o = oldTeam, o != newTeam { return t("Geliştirici imzası eşleşmedi, güncelleme iptal edildi") }
        guard Shell.exec("/usr/sbin/spctl", ["--assess", "--type", "execute", staged.path]).code == 0 else {
            return t("Apple onayı (notarization) doğrulanamadı, güncelleme iptal edildi")
        }
        let newVer = (Bundle(url: staged)?.infoDictionary?["CFBundleShortVersionString"] as? String) ?? (a.latest ?? "?")

        // 4) Uygulama açıksa düzgünce kapat (zorla kapatmaz, kaydedilmemiş iş kaybolmasın)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: a.bundleID)
        let wasRunning = !running.isEmpty
        if wasRunning {
            running.forEach { $0.terminate() }
            var waited = 0.0
            while waited < 15 && NSRunningApplication.runningApplications(withBundleIdentifier: a.bundleID).contains(where: { !$0.isTerminated }) {
                Thread.sleep(forTimeInterval: 0.5); waited += 0.5
            }
            if NSRunningApplication.runningApplications(withBundleIdentifier: a.bundleID).contains(where: { !$0.isTerminated }) {
                return t("Uygulama kapanmadı; kaydedip kapatın, sonra tekrar deneyin")
            }
        }

        // 5) Eskisini Çöp Kutusu'na taşı, yenisini yerine koy (hata olursa eskisi geri gelir)
        var oldInTrash: NSURL? = nil
        do {
            try fm.trashItem(at: a.url, resultingItemURL: &oldInTrash)
        } catch {
            if wasRunning { DispatchQueue.main.async { NSWorkspace.shared.open(a.url) } }
            return t("Bu uygulama yönetici izniyle kurulmuş; uygulamanın kendi menüsünden güncelleyin")
        }
        if Shell.exec("/usr/bin/ditto", [staged.path, a.url.path]).code != 0 {
            if let back = oldInTrash as URL? { try? fm.moveItem(at: back, to: a.url) }
            return t("Kurulum tamamlanamadı, eski sürüm geri yüklendi")
        }
        Log.action("Güncellendi: \(a.name) \(a.installed) -> \(newVer)")
        if wasRunning { DispatchQueue.main.async { NSWorkspace.shared.open(a.url) } }
        return t("{0} sürümüne güncellendi (eski sürüm Çöp Kutusu'nda)", newVer)
    }
}
