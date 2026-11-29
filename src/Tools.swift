import Foundation
import AppKit
import CoreServices

// MARK: - Temizlik
struct CleanItem: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let category: String
    let reason: String
    let bytes: Int64
    var selected: Bool
}

enum Cleaner {
    /// Tek du çağrısıyla boyut (bayt) haritası.
    static func sizes(of urls: [URL]) -> [String: Int64] {
        var res: [String: Int64] = [:]
        var i = 0
        while i < urls.count {
            let chunk = Array(urls[i..<min(i + 200, urls.count)])
            i += 200
            let out = Shell.exec("/usr/bin/du", ["-sk"] + chunk.map { $0.path }).out
            for line in out.split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 1)
                if parts.count == 2, let k = Int64(parts[0].trimmingCharacters(in: .whitespaces)) { res[String(parts[1])] = k * 1024 }
            }
        }
        return res
    }

    static func scan() -> [CleanItem] {
        let fm = FileManager.default
        var items: [CleanItem] = []
        let dl = Paths.h("Downloads")
        let entries = (try? fm.contentsOfDirectory(at: dl, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                                   options: [.skipsHiddenFiles])) ?? []
        let isDir: (URL) -> Bool = { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let modDate: (URL) -> Date = { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date() }
        let sizeMap = sizes(of: entries)

        // 1) Kurulum dosyaları
        for u in entries where ["pkg", "dmg", "mpkg"].contains(u.pathExtension.lowercased()) {
            let fresh = Date().timeIntervalSince(modDate(u)) < 14 * 86400
            items.append(CleanItem(url: u, category: t("Kurulum dosyası"),
                                   reason: fresh ? t("Yeni indirilmiş. Henüz kurmadıysanız saklayın.") : t("Uygulama kurulduktan sonra gereksizdir, tekrar indirilebilir."),
                                   bytes: sizeMap[u.path] ?? 0, selected: !fresh))
        }

        // 2) Açılmış kopyası duran zip arşivleri
        let folders = entries.filter(isDir)
        for z in entries where z.pathExtension.lowercased() == "zip" {
            let listing = Shell.exec("/usr/bin/unzip", ["-Z1", z.path])
            guard listing.code == 0 else { continue }
            let files = listing.out.split(separator: "\n").map(String.init)
                .filter { !$0.hasSuffix("/") && !$0.hasPrefix("__MACOSX/") && !$0.hasSuffix(".DS_Store") }
            guard !files.isEmpty else { continue }
            let tops = Set(files.map { String($0.split(separator: "/", maxSplits: 1).first ?? "") })
            let nested = tops.count == 1 && files.allSatisfy { $0.contains("/") }
            let baseRaw = nested ? (tops.first ?? "") : z.deletingPathExtension().lastPathComponent
            let base = baseRaw.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression)
            guard !base.isEmpty else { continue }
            let samples = files.prefix(5).map { nested ? String($0.split(separator: "/", maxSplits: 1).last ?? "") : $0 }
            for f in folders where f.lastPathComponent.hasPrefix(base) {
                guard samples.allSatisfy({ fm.fileExists(atPath: f.appendingPathComponent($0).path) }) else { continue }
                let cnt = Int(Shell.run("find \(shq(f.path)) -type f ! -name .DS_Store | wc -l").out
                    .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
                if cnt == files.count {
                    items.append(CleanItem(url: z, category: t("Kopya arşiv"),
                                           reason: t("\"{0}\" klasöründe aynı {1} dosya zaten açılmış.", f.lastPathComponent, cnt),
                                           bytes: sizeMap[z.path] ?? 0, selected: true))
                    break
                }
            }
        }

        // 3) Büyük önbellekler (uygulamalar gerektiğinde yeniden oluşturur)
        let cacheDir = Paths.h("Library/Caches")
        let caches = ((try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix("com.apple.") }
        let cacheSizes = sizes(of: caches)
        for u in caches {
            let b = cacheSizes[u.path] ?? 0
            if b > 200 * 1_048_576 {
                items.append(CleanItem(url: u, category: t("Önbellek"), reason: t("Uygulama gerektiğinde kendiliğinden yeniden oluşturur."),
                                       bytes: b, selected: true))
            }
        }

        // 4) Büyük ve uzun süredir dokunulmamış dosyalar (karar sizin, seçili gelmez)
        let taken = Set(items.map { $0.url.path })
        let cutoff = Date().addingTimeInterval(-180 * 86400)
        for u in entries where !taken.contains(u.path) {
            let b = sizeMap[u.path] ?? 0
            let m = modDate(u)
            if b > 500 * 1_048_576 && m < cutoff {
                let months = Int(Date().timeIntervalSince(m) / (30 * 86400))
                items.append(CleanItem(url: u, category: t("Büyük ve eski"), reason: t("{0} aydır değişmedi. Gerekip gerekmediğine siz karar verin.", months),
                                       bytes: b, selected: false))
            }
        }
        return items.sorted { ($0.selected ? 1 : 0, $0.bytes) > ($1.selected ? 1 : 0, $1.bytes) }
    }

    /// Dosyaları silmez, Çöp Kutusu'na taşır (geri alınabilir).
    static func trash(_ urls: [URL]) -> (done: [URL], failed: [String]) {
        var done: [URL] = []
        var failed: [String] = []
        for u in urls {
            do {
                try FileManager.default.trashItem(at: u, resultingItemURL: nil)
                done.append(u)
                Log.action("Çöp Kutusu'na taşındı: \(tilde(u.path))")
            } catch {
                if finderTrash(u) { done.append(u); Log.action("Çöp Kutusu'na taşındı (Finder): \(tilde(u.path))") }
                else { failed.append(u.path) }
            }
        }
        return (done, failed)
    }

    static func finderTrash(_ u: URL) -> Bool {
        Shell.exec("/usr/bin/osascript", ["-e", "on run argv", "-e", "tell application \"Finder\" to delete (POSIX file (item 1 of argv) as alias)",
                                          "-e", "end run", u.path]).code == 0
    }

    static func emptyTrash() -> Bool {
        let ok = Shell.exec("/usr/bin/osascript", ["-e", "tell application \"Finder\" to empty trash"]).code == 0
        if ok { Log.action("Çöp Kutusu boşaltıldı") }
        return ok
    }
}

// MARK: - Unutulan uygulamalar
struct AppEntry: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let lastUsed: Date?
    var bytes: Int64
}

enum AppScanner {
    static let skipPrefixes = ["com.apple.", BUNDLE_ID, "com.anthropic."]

    static func bundles(in dir: URL) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] {
            if u.pathExtension == "app" { out.append(u) }
            else if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                for v in (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                where v.pathExtension == "app" { out.append(v) }
            }
        }
        return out
    }

    static func lastUsed(_ u: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, u as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    static func scan(days: Int = 90) -> [AppEntry] {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
        var list: [AppEntry] = []
        for d in [URL(fileURLWithPath: "/Applications"), Paths.h("Applications")] {
            for a in bundles(in: d) {
                let bid = Bundle(url: a)?.bundleIdentifier ?? ""
                if skipPrefixes.contains(where: { bid.hasPrefix($0) }) || running.contains(a.path) { continue }
                let last = lastUsed(a)
                if let l = last, l > cutoff { continue }
                list.append(AppEntry(url: a, name: a.deletingPathExtension().lastPathComponent, lastUsed: last, bytes: 0))
            }
        }
        let sz = Cleaner.sizes(of: list.map { $0.url })
        return list.map { e -> AppEntry in var x = e; x.bytes = sz[e.url.path] ?? 0; return x }.sorted { $0.bytes > $1.bytes }
    }
}

// MARK: - Açılış servisleri
struct AgentItem: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let label: String
    let scope: String
    let disabled: Bool
    var isSystem: Bool { !url.path.hasPrefix(Paths.home.path) }
    var vendor: String { Startup.vendor(label) }
}

enum Startup {
    static let known: [(String, String)] = [
        ("com.google.GoogleUpdater", "Chrome güncelleyicisi. Güvenlik için açık kalması önerilir."),
        ("com.google.keystone", "Google güncelleyicisi."),
        ("com.grammarly", "Grammarly yazım asistanı ve güncelleyicisi."),
        ("com.macpaw.CleanMyMac", "CleanMyMac arka plan servisi."),
        ("com.adguard", "AdGuard reklam engelleyici / VPN yardımcısı."),
        ("com.adobe.ARMDC", "Adobe Acrobat otomatik güncelleyicisi."),
        ("com.adobe", "Adobe yardımcı servisi."),
        ("com.microsoft", "Microsoft güncelleyici veya yardımcı servis."),
        ("com.zoom", "Zoom yardımcı servisi."),
        ("com.dropbox", "Dropbox servisi."),
    ]
    static func describe(_ label: String) -> String { t(known.first { label.hasPrefix($0.0) }?.1 ?? "Üçüncü taraf arka plan servisi.") }
    static func vendor(_ label: String) -> String {
        let names = ["google": "Google", "grammarly": "Grammarly", "macpaw": "CleanMyMac", "adguard": "AdGuard",
                     "adobe": "Adobe", "microsoft": "Microsoft", "zoom": "Zoom", "dropbox": "Dropbox"]
        let parts = label.split(separator: ".")
        guard parts.count > 1 else { return label }
        let key = String(parts[1]).lowercased()
        return names[key] ?? String(parts[1]).capitalized
    }

    static func scan() -> [AgentItem] {
        let fm = FileManager.default
        var out: [AgentItem] = []
        let dirs: [(String, String, Bool)] = [
            (Paths.h("Library/LaunchAgents").path, "Kullanıcı", false),
            ("/Library/LaunchAgents", "Sistem", false),
            ("/Library/LaunchDaemons", "Sistem servisi", false),
            (Paths.disabledAgents.path, "Kullanıcı", true),
            (Paths.systemDisabled + "/agents", "Sistem", true),
        ]
        for (dir, scope, disabled) in dirs {
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".plist") {
                let u = URL(fileURLWithPath: dir).appendingPathComponent(f)
                let label = (NSDictionary(contentsOf: u)?["Label"] as? String) ?? (f as NSString).deletingPathExtension
                if label == BUNDLE_ID { continue }
                out.append(AgentItem(url: u, label: label, scope: scope, disabled: disabled))
            }
        }
        return out.sorted { ($0.disabled ? 1 : 0, $0.vendor, $0.label) < ($1.disabled ? 1 : 0, $1.vendor, $1.label) }
    }

    static func setUser(_ a: AgentItem, enabled: Bool) -> String? {
        let fm = FileManager.default
        let uid = getuid()
        if enabled {
            let dest = Paths.h("Library/LaunchAgents").appendingPathComponent(a.url.lastPathComponent)
            do { try fm.moveItem(at: a.url, to: dest) } catch { return error.localizedDescription }
            Shell.exec("/bin/launchctl", ["bootstrap", "gui/\(uid)", dest.path])
            Log.action("Açılış servisi geri açıldı: \(a.label)")
        } else {
            Shell.exec("/bin/launchctl", ["bootout", "gui/\(uid)/\(a.label)"])
            let dest = Paths.disabledAgents.appendingPathComponent(a.url.lastPathComponent)
            try? fm.removeItem(at: dest)
            do { try fm.moveItem(at: a.url, to: dest) } catch { return error.localizedDescription }
            Log.action("Açılış servisi kapatıldı: \(a.label)")
        }
        return nil
    }

    static func setSystem(_ a: AgentItem, enabled: Bool) -> (ok: Bool, out: String) {
        let uid = getuid()
        let store = Paths.systemDisabled + "/agents"
        let script: String
        if enabled {
            let isDaemon = FileManager.default.fileExists(atPath: store + "/.daemon-" + a.url.lastPathComponent)
            let dest = (isDaemon ? "/Library/LaunchDaemons/" : "/Library/LaunchAgents/") + a.url.lastPathComponent
            script = """
            mv -f \(shq(a.url.path)) \(shq(dest))
            chown root:wheel \(shq(dest)); chmod 644 \(shq(dest))
            rm -f \(shq(store + "/.daemon-" + a.url.lastPathComponent))
            \(isDaemon ? "launchctl bootstrap system \(shq(dest))" : "launchctl bootstrap gui/\(uid) \(shq(dest))") 2>/dev/null
            exit 0
            """
        } else {
            let isDaemon = a.url.path.hasPrefix("/Library/LaunchDaemons")
            script = """
            mkdir -p \(shq(store))
            launchctl bootout \(isDaemon ? "system" : "gui/\(uid)")/\(shq(a.label)) 2>/dev/null
            \(isDaemon ? "touch \(shq(store + "/.daemon-" + a.url.lastPathComponent))" : "true")
            mv -f \(shq(a.url.path)) \(shq(store + "/"))
            exit 0
            """
        }
        let r = Shell.runAsAdmin(script, prompt: enabled ? t("MacBakım, {0} servisini açmak için yönetici onayı istiyor.", a.vendor)
                                                          : t("MacBakım, {0} servisini kapatmak için yönetici onayı istiyor.", a.vendor))
        if r.ok { Log.action("Sistem servisi \(enabled ? "açıldı" : "kapatıldı"): \(a.label)") }
        return r
    }
}

// MARK: - Microsoft 365
struct MSPlan {
    var user: [String] = []
    var system: [String] = []
    var receipts: [String] = []
    var running: [String] = []
    var isEmpty: Bool { user.isEmpty && system.isEmpty && receipts.isEmpty }
    var count: Int { user.count + system.count + receipts.count }
}

enum Microsoft {
    static let userPatterns = [
        "~/Library/Containers/com.microsoft.*", "~/Library/Containers/*UBF8T346G9*",
        "~/Library/Group\\ Containers/UBF8T346G9.*", "~/Library/Group\\ Containers/group.com.microsoft.*",
        "~/Library/Application\\ Scripts/UBF8T346G9.*", "~/Library/Application\\ Scripts/com.microsoft.*",
        "~/Library/Application\\ Scripts/group.com.microsoft.*",
        "~/Library/Application\\ Support/Microsoft", "~/Library/Application\\ Support/Microsoft\\ *",
        "~/Library/Application\\ Support/com.microsoft.*", "~/Library/Application\\ Support/Teams",
        "~/Library/Preferences/com.microsoft.*", "~/Library/Preferences/UBF8T346G9.*",
        "~/Library/Caches/com.microsoft.*", "~/Library/Caches/Microsoft*",
        "~/Library/HTTPStorages/com.microsoft.*", "~/Library/Saved\\ Application\\ State/com.microsoft.*",
        "~/Library/Cookies/com.microsoft.*", "~/Library/WebKit/com.microsoft.*", "~/Library/Logs/Microsoft*",
        "~/Library/LaunchAgents/com.microsoft.*", "~/Applications/Microsoft\\ *.app",
        "~/Downloads/Microsoft_365_and_Office*Installer.pkg", "~/Downloads/Microsoft_Office*Installer.pkg",
    ]
    static let systemPatterns = [
        "/Applications/Microsoft\\ Word.app", "/Applications/Microsoft\\ Excel.app", "/Applications/Microsoft\\ PowerPoint.app",
        "/Applications/Microsoft\\ Outlook.app", "/Applications/Microsoft\\ OneNote.app", "/Applications/Microsoft\\ Teams*.app",
        "/Applications/OneDrive.app", "/Applications/Microsoft\\ Defender*.app",
        "/Library/Application\\ Support/Microsoft", "/Library/LaunchAgents/com.microsoft.*", "/Library/LaunchDaemons/com.microsoft.*",
        "/Library/PrivilegedHelperTools/com.microsoft.*", "/Library/Preferences/com.microsoft.*",
        "/Library/Audio/Plug-Ins/HAL/MSTeamsAudioDevice.driver", "/Library/Caches/com.microsoft.*", "/Library/Logs/Microsoft*",
    ]
    static let updaterPatterns = [
        "/Applications/Microsoft\\ Word.app", "/Applications/Microsoft\\ Excel.app", "/Applications/Microsoft\\ PowerPoint.app",
        "/Applications/Microsoft\\ Outlook.app", "/Applications/Microsoft\\ Teams*.app", "/Applications/OneDrive.app",
        "/Library/Application\\ Support/Microsoft/MAU2.0", "/Library/LaunchAgents/com.microsoft.*",
        "/Library/LaunchDaemons/com.microsoft.*", "~/Library/LaunchAgents/com.microsoft.*",
    ]

    static func receipts() -> [String] {
        Shell.exec("/usr/sbin/pkgutil", ["--pkgs"]).out.split(separator: "\n").map(String.init)
            .filter { $0.lowercased().hasPrefix("com.microsoft") }
    }

    static func plan() -> MSPlan {
        let running = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            (app.bundleIdentifier ?? "").hasPrefix("com.microsoft") ? (app.localizedName ?? app.bundleIdentifier) : nil
        }
        return MSPlan(user: Shell.glob(userPatterns), system: Shell.glob(systemPatterns), receipts: receipts(), running: running)
    }

    static func reappeared() -> [String] { Shell.glob(updaterPatterns).map { tilde($0) } }

    static func quitApps() {
        let apps = NSWorkspace.shared.runningApplications.filter { ($0.bundleIdentifier ?? "").hasPrefix("com.microsoft") }
        guard !apps.isEmpty else { return }
        apps.forEach { $0.terminate() }
        Thread.sleep(forTimeInterval: 3)
        apps.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
    }

    /// Kullanıcı klasöründeki kalıntıları Çöp Kutusu'na taşır (şifre gerekmez).
    static func removeUser(_ plan: MSPlan) -> (done: Int, failed: [String]) {
        quitApps()
        let r = Cleaner.trash(plan.user.map { URL(fileURLWithPath: $0) })
        return (r.done.count, r.failed)
    }

    /// Sistem dosyaları ve kurulum kayıtları için yönetici betiği. Her şey Çöp Kutusu'na taşınır.
    static func adminScript(_ plan: MSPlan, extra: [String]) -> String {
        let uid = getuid()
        var s = """
        setopt nullglob
        T=\(shq(Paths.h(".Trash").path))
        mkdir -p "$T"
        mvt() { local p="$1"; [[ -e "$p" ]] || return 0; local d="$T/${p:t}"; [[ -e "$d" ]] && d="$d-$(date +%s)"; mv "$p" "$d" && chown -R \(uid) "$d"; }
        for f in /Library/LaunchDaemons/com.microsoft.*.plist; do l=$(/usr/libexec/PlistBuddy -c 'Print :Label' "$f" 2>/dev/null); [[ -n "$l" ]] && launchctl bootout system/"$l" 2>/dev/null; done
        for f in /Library/LaunchAgents/com.microsoft.*.plist; do l=$(/usr/libexec/PlistBuddy -c 'Print :Label' "$f" 2>/dev/null); [[ -n "$l" ]] && launchctl bootout gui/\(uid)/"$l" 2>/dev/null; done
        pkill -f '/Microsoft' 2>/dev/null

        """
        for p in plan.system + extra { s += "mvt \(shq(p))\n" }
        for r in plan.receipts { s += "pkgutil --forget \(shq(r)) >/dev/null 2>&1\n" }
        s += "exit 0\n"
        return s
    }
}

// MARK: - Adobe güncelleyicisi
enum Adobe {
    static var store: String { Paths.systemDisabled + "/adobe" }
    static func updaterPlists() -> [String] {
        Shell.glob(["/Library/LaunchDaemons/com.adobe.ARM*.plist", "/Library/LaunchAgents/com.adobe.ARM*.plist"])
    }
    static var isUpdaterActive: Bool { !updaterPlists().isEmpty }
    static var isInstalled: Bool {
        !Shell.glob(["/Applications/Adobe\\ Acrobat*/*.app", "/Applications/Adobe\\ Acrobat*.app"]).isEmpty
    }

    static func disable() -> (ok: Bool, out: String) {
        let uid = getuid()
        let script = """
        setopt nullglob
        D=\(shq(store))
        mkdir -p "$D"
        for f in /Library/LaunchDaemons/com.adobe.ARM*.plist; do l=$(/usr/libexec/PlistBuddy -c 'Print :Label' "$f" 2>/dev/null); [[ -n "$l" ]] && launchctl bootout system/"$l" 2>/dev/null; touch "$D/.daemon-${f:t}"; mv -f "$f" "$D/"; done
        for f in /Library/LaunchAgents/com.adobe.ARM*.plist; do l=$(/usr/libexec/PlistBuddy -c 'Print :Label' "$f" 2>/dev/null); [[ -n "$l" ]] && launchctl bootout gui/\(uid)/"$l" 2>/dev/null; mv -f "$f" "$D/"; done
        pkill -f 'ARMDC' 2>/dev/null
        for P in /Library/Preferences/com.adobe.Acrobat.Pro.plist /Library/Preferences/com.adobe.Reader.plist; do
          /usr/libexec/PlistBuddy -c 'Add :DC dict' "$P" >/dev/null 2>&1
          /usr/libexec/PlistBuddy -c 'Add :DC:FeatureLockdown dict' "$P" >/dev/null 2>&1
          /usr/libexec/PlistBuddy -c 'Delete :DC:FeatureLockdown:bUpdater' "$P" >/dev/null 2>&1
          /usr/libexec/PlistBuddy -c 'Add :DC:FeatureLockdown:bUpdater bool false' "$P" >/dev/null 2>&1
          chmod 644 "$P" 2>/dev/null
        done
        exit 0
        """
        let r = Shell.runAsAdmin(script, prompt: t("MacBakım, Adobe Acrobat otomatik güncellemesini durdurmak için yönetici onayı istiyor."))
        if r.ok { Store.update { $0.adobeDisabledAt = Date() }; Log.action("Adobe güncelleyicisi durduruldu") }
        return r
    }

    static func restore() -> (ok: Bool, out: String) {
        let script = """
        setopt nullglob
        D=\(shq(store))
        for f in "$D"/*.plist; do
          if [[ -e "$D/.daemon-${f:t}" ]]; then t=/Library/LaunchDaemons; else t=/Library/LaunchAgents; fi
          mv -f "$f" "$t/"; chown root:wheel "$t/${f:t}"; chmod 644 "$t/${f:t}"; rm -f "$D/.daemon-${f:t}"
          [[ $t == /Library/LaunchDaemons ]] && launchctl bootstrap system "$t/${f:t}" 2>/dev/null
        done
        for P in /Library/Preferences/com.adobe.Acrobat.Pro.plist /Library/Preferences/com.adobe.Reader.plist; do
          /usr/libexec/PlistBuddy -c 'Delete :DC:FeatureLockdown:bUpdater' "$P" >/dev/null 2>&1
        done
        exit 0
        """
        let r = Shell.runAsAdmin(script, prompt: t("MacBakım, Adobe Acrobat güncellemesini yeniden açmak için yönetici onayı istiyor."))
        if r.ok { Store.update { $0.adobeDisabledAt = nil }; Log.action("Adobe güncelleyicisi geri açıldı") }
        return r
    }
}

// MARK: - macOS güncellemeleri, eylemler, kurulum
enum Updates {
    static func check() -> String {
        let out = Shell.exec("/usr/sbin/softwareupdate", ["-l"]).out
        if out.contains("No new software available") { return "macOS güncel" }
        let titles = out.split(separator: "\n").compactMap { line -> String? in
            guard let r = line.range(of: "Title: ") else { return nil }
            return String(line[r.upperBound...].split(separator: ",").first ?? "")
        }
        return titles.isEmpty ? "Kontrol edilemedi" : "Güncelleme var: " + titles.joined(separator: "; ")
    }
    /// Kayıtlı özet her zaman Türkçe anahtardır; ekranda seçili dile çevrilir.
    static func hasUpdate(_ s: String) -> Bool { s.hasPrefix("Güncelleme var") }
    static func display(_ s: String) -> String {
        if s.isEmpty { return t("Henüz kontrol edilmedi") }
        if s.hasPrefix("Güncelleme var: ") { return t("Güncelleme var: {0}", String(s.dropFirst("Güncelleme var: ".count))) }
        return t(s)
    }
}

enum Actions {
    static func restart() { Shell.exec("/usr/bin/osascript", ["-e", "tell application \"loginwindow\" to «event aevtrrst»"]) }
    static func open(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }
    static func openLoginItems() { open("x-apple.systempreferences:com.apple.LoginItems-Settings.extension") }
    static func openSoftwareUpdate() { open("x-apple.systempreferences:com.apple.Software-Update-Settings.extension") }
    static func openAppStoreUpdates() { open("macappstore://showUpdatesPage") }
}

enum Installer {
    static func ensureLaunchAgent(_ on: Bool) {
        let p = Paths.launchAgent
        if !on { try? FileManager.default.removeItem(at: p); return }
        guard let exe = Bundle.main.executablePath, exe.contains(".app/") else { return }
        if let cur = NSDictionary(contentsOf: p), (cur["ProgramArguments"] as? [String])?.first == exe { return }
        let plist: NSDictionary = [
            "Label": BUNDLE_ID,
            "ProgramArguments": [exe, "--background"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
        ]
        try? FileManager.default.createDirectory(at: p.deletingLastPathComponent(), withIntermediateDirectories: true)
        plist.write(to: p, atomically: true)
    }
}

enum IconMaker {
    static func make(_ dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let sizes: [(String, Int)] = [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                                      ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)]
        for (name, px) in sizes {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            let s = CGFloat(px)
            let inset = s * 0.09
            let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
            let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
            let grad = NSGradient(starting: NSColor(calibratedRed: 0.13, green: 0.80, blue: 0.60, alpha: 1),
                                  ending: NSColor(calibratedRed: 0.04, green: 0.42, blue: 0.72, alpha: 1))
            grad?.draw(in: path, angle: -90)
            let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.42, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            if let img = NSImage(systemSymbolName: "leaf.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
                let isz = img.size
                img.draw(in: NSRect(x: (s - isz.width) / 2, y: (s - isz.height) / 2, width: isz.width, height: isz.height))
            }
            NSGraphicsContext.restoreGraphicsState()
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
            }
        }
    }
}
