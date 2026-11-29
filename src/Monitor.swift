import Foundation
import AppKit
import Combine

struct Warn: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let advice: String
}

/// Ham değerler Türkçe anahtardır; ekranda t(rawValue) ile seçili dile çevrilir.
enum Pane: String, CaseIterable, Identifiable {
    case overview = "Genel Bakış"
    case alerts = "Uyarılar"
    case cleanup = "Temizlik"
    case updates = "Uygulama Güncellemeleri"
    case apps = "Unutulan Uygulamalar"
    case startup = "Açılış Servisleri"
    case tasks = "Özel Görevler"
    case settings = "Ayarlar"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .alerts: return "exclamationmark.triangle"
        case .cleanup: return "trash"
        case .updates: return "arrow.triangle.2.circlepath"
        case .apps: return "square.grid.2x2"
        case .startup: return "power"
        case .tasks: return "wrench.and.screwdriver"
        case .settings: return "gearshape"
        }
    }
}

enum Levels {
    static func cpu(_ s: Snapshot) -> Int { s.cpu > 85 ? 2 : (s.cpu > 60 ? 1 : 0) }
    static func mem(_ s: Snapshot, _ c: Config) -> Int {
        (s.pressure >= 4 || s.memFreePct < 10) ? 2 : ((s.pressure >= 2 || Double(s.memFreePct) < c.memFreePctMin) ? 1 : 0)
    }
    static func swap(_ s: Snapshot, _ c: Config) -> Int { s.swapUsedGB > c.swapGBMax ? 2 : (s.swapUsedGB > 1 ? 1 : 0) }
    static func disk(_ s: Snapshot, _ c: Config) -> Int { s.diskFreePct < 10 ? 2 : (s.diskFreePct < c.diskFreePctMin ? 1 : 0) }
    static func chrome(_ s: Snapshot, _ c: Config) -> Int {
        s.chromeMB / 1024 > c.chromeGBMax ? 2 : (s.chromeMB / 1024 > c.chromeGBMax * 0.6 ? 1 : 0)
    }
    static func uptime(_ s: Snapshot, _ c: Config) -> Int { s.uptimeDays > 30 ? 2 : (s.uptimeDays > c.uptimeDaysMax ? 1 : 0) }
}

// MARK: - Canlı izleme ve uyarılar
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var snap = Snapshot()
    @Published var warnings: [Warn] = []
    @Published var config = Config.load()
    @Published var chromeTabs: Int? = nil
    @Published var section: Pane? = .overview
    @Published var report: HealthReport? = nil
    @Published var scanning = false
    @Published var sysInfo = ""

    var notify = true
    private let sampler = Sampler()
    private let queue = DispatchQueue(label: "macbakim.sampler", qos: .utility)
    private let watchQueue = DispatchQueue(label: "macbakim.watch", qos: .background)
    private var timer: Timer?
    private var hotSince: [String: Date] = [:]
    private var extra: [Warn] = []
    private var tick = 0
    private var bag = Set<AnyCancellable>()
    static let ignoredCPU: Set<String> = ["kernel_task", "WindowServer", "MacBakim", "launchd"]

    init() {
        Lang.current = Lang(rawValue: config.language) ?? .tr
    }

    func start() {
        Store.update { s in if s.installedAt == nil { s.installedAt = Date() } }
        queue.async {
            _ = self.sampler.cpu()
            let info = SystemInfo.summary
            DispatchQueue.main.async { self.sysInfo = info }
        }
        // Ayarlar değişince kaydet (SwiftUI onChange yerine; macOS 13 ile de uyumlu)
        $config.dropFirst().removeDuplicates()
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.saveConfig() }
            .store(in: &bag)
        $config.map { $0.language }.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] l in self?.languageChanged(l) }
            .store(in: &bag)
        refresh()
        reschedule()
    }

    /// Dil değişince metinleri yeni dilde yeniden üretir.
    func languageChanged(_ l: String) {
        Lang.current = Lang(rawValue: l) ?? .tr
        evaluate()
        watchQueue.async {
            let e = Watchers.check()
            DispatchQueue.main.async { self.extra = e; self.evaluate() }
        }
        if report != nil { runFullScan() }
        let cm = CleanupModel.shared
        cm.message = ""
        if cm.scanned { cm.scanned = false; cm.scan() }
        UpdatesModel.shared.message = ""
        AppsModel.shared.message = ""
        StartupModel.shared.message = ""
        TasksModel.shared.message = ""
    }

    func reschedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(5, config.intervalSec), repeats: true) { [weak self] _ in self?.refresh() }
    }

    func saveConfig() {
        config.save()
        reschedule()
        Installer.ensureLaunchAgent(config.launchAtLogin)
    }

    func refresh() {
        tick += 1
        let t0 = tick
        let checkTabs = config.chromeTabCheck
        let every = max(1, Int(300 / max(5, config.intervalSec)))      // ~5 dk
        queue.async {
            let s = self.sampler.snapshot(withApps: true)
            let tabs: Int? = (checkTabs && t0 % every == 1 % every) ? ChromeInfo.tabCount() : nil
            DispatchQueue.main.async {
                self.snap = s
                if let tabs = tabs { self.chromeTabs = tabs }
                if !ChromeInfo.isRunning() { self.chromeTabs = nil }
                self.evaluate()
            }
        }
        if t0 % (every * 2) == 1 % (every * 2) {                          // ~10 dk
            watchQueue.async {
                let e = Watchers.check()
                DispatchQueue.main.async { self.extra = e; self.evaluate() }
            }
        }
    }

    func evaluate() {
        let s = snap, c = config
        var w: [Warn] = []
        if s.pressure >= 2 || Double(s.memFreePct) < c.memFreePctMin {
            let top = s.apps.sorted { $0.memMB > $1.memMB }.prefix(3).map { "\($0.name) \(mbs($0.memMB))" }.joined(separator: listSep)
            w.append(Warn(id: "memory", title: t("Bellek baskısı: {0}", s.pressureText),
                          detail: t("Boş bellek {0}. En çok kullananlar: {1}.", pct(Double(s.memFreePct)), top),
                          advice: t("Kullanmadığınız uygulamaları ve Chrome sekmelerini kapatın.")))
        }
        if s.swapUsedGB > c.swapGBMax {
            w.append(Warn(id: "swap", title: t("Takas alanında {0} birikti", gbs(s.swapUsedGB)),
                          detail: t("RAM yetmediği için Mac diske yazıyor, bu yavaşlatır."),
                          advice: t("Mac'i yeniden başlatın.")))
        }
        let now = Date()
        var hotNow = Set<String>()
        for a in s.apps where a.cpu >= c.cpuAppPct && !AppState.ignoredCPU.contains(a.name) {
            hotNow.insert(a.name)
            let since = hotSince[a.name] ?? now
            hotSince[a.name] = since
            let mins = now.timeIntervalSince(since) / 60
            if mins >= c.cpuSustainMin {
                w.append(Warn(id: "cpu:\(a.name)", title: t("{0} işlemciyi yoruyor", a.name),
                              detail: t("{0} dakikadır {1} işlemci kullanıyor.", Int(mins), pct(a.cpu)),
                              advice: t("Gerekmiyorsa bu uygulamadan çıkın.")))
            }
        }
        // Intel Mac'lerde kernel_task'ın uzun süre yüksek olması ısı nedeniyle işlemcinin frenlendiğini gösterir.
        if IS_INTEL, let k = s.apps.first(where: { $0.name == "kernel_task" }), k.cpu >= 100 {
            hotNow.insert("kernel_task")
            let since = hotSince["kernel_task"] ?? now
            hotSince["kernel_task"] = since
            if now.timeIntervalSince(since) >= 120 {
                w.append(Warn(id: "intelheat", title: t("Mac ısındığı için yavaşlıyor"),
                              detail: t("kernel_task {0} işlemci kullanıyor. Intel Mac'lerde bu, macOS'un ısıyı düşürmek için işlemciyi frenlediği anlamına gelir.", pct(k.cpu)),
                              advice: t("Ağır uygulamaları ve fazla Chrome sekmelerini kapatın, Mac'i sert ve düz bir zemine koyun.")))
            }
        }
        hotSince = hotSince.filter { hotNow.contains($0.key) }
        if s.chromeMB / 1024 > c.chromeGBMax {
            w.append(Warn(id: "chrome", title: t("Chrome {0} RAM kullanıyor", mbs(s.chromeMB)),
                          detail: t("{0} Chrome işlemi", s.chromeProcs) + (chromeTabs.map { t(", {0} sekme açık.", $0) } ?? "."),
                          advice: t("Kullanmadığınız sekmeleri kapatın.")))
        } else if let tabs = chromeTabs, Double(tabs) > c.chromeTabsMax {
            w.append(Warn(id: "chrometabs", title: t("Chrome'da {0} sekme açık", tabs),
                          detail: t("Sekmeler {0} RAM kullanıyor.", mbs(s.chromeMB)),
                          advice: t("Kullanmadığınız sekmeleri kapatın.")))
        }
        if s.diskTotalGB > 0 && s.diskFreePct < c.diskFreePctMin {
            w.append(Warn(id: "disk", title: t("Disk doluyor"), detail: t("Sadece {0} boş ({1}).", gbs(s.diskFreeGB), pct(s.diskFreePct)),
                          advice: t("MacBakım > Temizlik bölümünü çalıştırın.")))
        }
        if s.uptimeDays > c.uptimeDaysMax {
            w.append(Warn(id: "uptime", title: t("{0} gündür yeniden başlatılmadı", Int(s.uptimeDays)),
                          detail: t("Uzun süre açık kalan Mac'te bellek şişer."), advice: t("Uygun bir anda Mac'i yeniden başlatın.")))
        }
        if s.thermal == .serious || s.thermal == .critical {
            w.append(Warn(id: "thermal", title: t("Mac çok ısındı"), detail: t("macOS performansı düşürüyor."),
                          advice: t("Ağır uygulamaları kapatın, havalandırmayı açık tutun.")))
        }
        w.append(contentsOf: extra)
        warnings = w
        for x in w { maybeNotify(x) }
    }

    private func maybeNotify(_ x: Warn) {
        guard notify, config.notificationsOn else { return }
        let base = String(x.id.split(separator: ":").first ?? "")
        let longCooldown = ["uptime", "update", "agent", "ms", "adobe", "monthly", "appupdates"].contains(base)
        let cooldown = (longCooldown ? 24 * 60 : config.cooldownMin) * 60
        if let last = Store.read().lastAlert?[x.id], Date().timeIntervalSince(last) < cooldown { return }
        Store.update { s in var m = s.lastAlert ?? [:]; m[x.id] = Date(); s.lastAlert = m }
        Notifier.shared.send("\(APP_NAME): \(x.title)", "\(x.detail) \(x.advice)")
        Log.alert("\(x.title) | \(x.detail)")
    }

    func clearExtra(_ id: String) {
        extra.removeAll { $0.id == id }
        evaluate()
    }

    func runFullScan() {
        guard !scanning else { return }
        scanning = true
        let c = config
        DispatchQueue.global(qos: .userInitiated).async {
            let st = Store.read()
            if st.lastUpdateCheck == nil || Date().timeIntervalSince(st.lastUpdateCheck!) > 86400 {
                let u = Updates.check()
                Store.update { $0.lastUpdateCheck = Date(); $0.updateSummary = u }
            }
            let sm = Sampler(); _ = sm.cpu(); Thread.sleep(forTimeInterval: 1)
            let s = sm.snapshot(withApps: true)
            let r = Health.build(s, c)
            Health.save(r)
            DispatchQueue.main.async {
                self.report = r
                self.scanning = false
                self.extra.removeAll { $0.id == "monthly" }
                self.evaluate()
            }
        }
    }
}

// MARK: - Arka plan denetimleri (yaklaşık 10 dakikada bir)
enum Watchers {
    static func agentPaths() -> [String] {
        var out: [String] = []
        for d in [Paths.h("Library/LaunchAgents").path, "/Library/LaunchAgents", "/Library/LaunchDaemons"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] where f.hasSuffix(".plist") { out.append(d + "/" + f) }
        }
        return out.sorted()
    }

    static func check() -> [Warn] {
        var w: [Warn] = []
        let st = Store.read()
        let now = agentPaths()
        if let known = st.knownAgents {
            for p in now where !known.contains(p) && !p.contains(BUNDLE_ID) {
                let name = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
                w.append(Warn(id: "agent:\(name)", title: t("Yeni arka plan servisi eklendi"),
                              detail: "\(name): \(Startup.describe(name))",
                              advice: t("Tanımıyorsanız MacBakım > Açılış Servisleri'nden kapatın.")))
            }
        }
        Store.update { $0.knownAgents = now }

        if st.microsoftRemovedAt != nil {
            let found = Microsoft.reappeared()
            if !found.isEmpty {
                w.append(Warn(id: "ms", title: t("Microsoft bileşeni geri geldi"), detail: found.prefix(3).joined(separator: ", "),
                              advice: t("MacBakım > Özel Görevler > Microsoft 365 > Kaldır.")))
            }
        }
        if st.adobeDisabledAt != nil && Adobe.isUpdaterActive {
            w.append(Warn(id: "adobe", title: t("Adobe güncelleyicisi yeniden kuruldu"), detail: t("Acrobat otomatik güncelleme servisi geri eklendi."),
                          advice: t("MacBakım > Özel Görevler > Adobe > Güncellemeyi Durdur.")))
        }
        if st.lastUpdateCheck == nil || Date().timeIntervalSince(st.lastUpdateCheck!) > 86400 {
            let u = Updates.check()
            Store.update { $0.lastUpdateCheck = Date(); $0.updateSummary = u }
        }
        let upd = Store.read().updateSummary ?? ""
        if Updates.hasUpdate(upd) {
            w.append(Warn(id: "update", title: t("macOS güncellemesi hazır"), detail: Updates.display(upd),
                          advice: t("Sistem Ayarları > Genel > Yazılım Güncelleme.")))
        }
        // Yüklü uygulamaların güncellik denetimi (günde bir)
        if st.lastAppUpdateCheck == nil || Date().timeIntervalSince(st.lastAppUpdateCheck!) > 86400 {
            _ = AppUpdates.scan()
        }
        let pending = Store.read().appUpdatesPending ?? []
        if !pending.isEmpty {
            let names = pending.prefix(4).joined(separator: ", ") + (pending.count > 4 ? " " + t("ve {0} tane daha", pending.count - 4) : "")
            w.append(Warn(id: "appupdates", title: t("{0} uygulamanın güncellemesi var", pending.count), detail: names,
                          advice: t("MacBakım > Uygulama Güncellemeleri > Tümünü Güncelle.")))
        }
        let ref = st.lastFullScan ?? st.installedAt ?? Date()
        let days = Date().timeIntervalSince(ref) / 86400
        if days > 30 {
            w.append(Warn(id: "monthly", title: t("Aylık bakım zamanı"), detail: t("Son tam tarama {0} gün önce yapıldı.", Int(days)),
                          advice: t("MacBakım > Genel Bakış > Tam Tarama.")))
        }
        return w
    }
}

// MARK: - Sağlık raporu
struct HealthLine: Identifiable {
    let id = UUID()
    let level: Int
    let area: String
    let text: String
}

struct HealthReport {
    let date: Date
    let score: Int
    let verdict: String
    let lines: [HealthLine]
    let recs: [String]

    var text: String {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm"
        var out = t("MacBakım Sağlık Raporu, {0}", df.string(from: date)) + "\n\(SystemInfo.summary)\n"
            + t("Skor: {0}/100 ({1})", score, verdict) + "\n\n"
        for l in lines { out += "\(["🟢", "🟡", "🔴"][min(2, l.level)]) \(l.area): \(l.text)\n" }
        if !recs.isEmpty {
            out += "\n" + t("Öneriler") + "\n"
            for (i, r) in recs.enumerated() { out += "\(i + 1). \(r)\n" }
        }
        return out
    }
}

enum Health {
    static func profiler(_ type: String, _ key: String, in out: String) -> String? {
        for l in out.split(separator: "\n") {
            let s = l.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix(key + ":") { return String(s.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    static func build(_ s: Snapshot, _ c: Config) -> HealthReport {
        var lines: [HealthLine] = []
        var recs: [String] = []

        let diskOut = Shell.exec("/usr/sbin/diskutil", ["info", "/"]).out
        let smart = profiler("", "SMART Status", in: diskOut) ?? "?"
        let dp = s.diskFreePct
        let dl = (smart == "Verified" || smart == "?") ? (dp < 10 ? 2 : (dp < 20 ? 1 : 0)) : 2
        lines.append(HealthLine(level: dl, area: t("Depolama"),
                                text: t("{0} boş / {1} ({2}), disk sağlığı: {3}", gbs(s.diskFreeGB), gbs(s.diskTotalGB), pct(dp),
                                        smart == "Verified" ? t("Sağlam") : smart)))
        if dp < 15 { recs.append(t("Disk doluyor: Temizlik bölümündeki önerilen dosyaları Çöp Kutusu'na taşıyın.")) }

        let ml = (s.pressure >= 4 || s.swapUsedGB > 6) ? 2 : ((s.pressure >= 2 || s.swapUsedGB > 2 || Double(s.memFreePct) < c.memFreePctMin) ? 1 : 0)
        lines.append(HealthLine(level: ml, area: t("Bellek"),
                                text: t("{0} / {1} kullanımda, takas {2}, baskı: {3}", gbs(s.memUsedGB), gbs(s.memTotalGB), gbs(s.swapUsedGB), s.pressureText)))
        if s.swapUsedGB > 2 { recs.append(t("Mac'i yeniden başlatın: takas alanında {0} birikmiş.", gbs(s.swapUsedGB))) }
        else if s.uptimeDays > 7 { recs.append(t("Mac'i yeniden başlatın: {0} gündür açık.", Int(s.uptimeDays))) }

        let pw = Shell.exec("/usr/sbin/system_profiler", ["SPPowerDataType"]).out
        if let mcText = profiler("", "Maximum Capacity", in: pw), let mc = Int(mcText.replacingOccurrences(of: "%", with: "")) {
            let cond = profiler("", "Condition", in: pw) ?? "Normal"
            let cycles = profiler("", "Cycle Count", in: pw) ?? "?"
            let bl = (mc < 70 || cond != "Normal") ? 2 : (mc < 80 ? 1 : 0)
            lines.append(HealthLine(level: bl, area: t("Pil"),
                                    text: t("{0} döngü, kapasite {1}, durum: {2}", cycles, pct(Double(mc)), cond == "Normal" ? t("Normal") : cond)))
            if bl > 0 { recs.append(t("Pil kapasitesi {0}: şarj süresi kısaldıysa Apple'da pil değişimini düşünün.", pct(Double(mc)))) }
        }

        let st = Store.read()
        let upd = st.updateSummary ?? ""
        let pendingApps = st.appUpdatesPending ?? []
        let ul = s.uptimeDays > 30 ? 2 : ((s.uptimeDays > 7 || Updates.hasUpdate(upd) || !pendingApps.isEmpty) ? 1 : 0)
        let appText = pendingApps.isEmpty ? t("uygulamalar güncel") : t("{0} uygulamanın güncellemesi var", pendingApps.count)
        lines.append(HealthLine(level: ul, area: t("Bakım"),
                                text: t("{0} gündür açık", Int(s.uptimeDays)) + listSep + Updates.display(upd) + listSep + appText))
        if Updates.hasUpdate(upd) { recs.append(t("macOS güncellemesini yükleyin (Sistem Ayarları > Yazılım Güncelleme).")) }
        if !pendingApps.isEmpty { recs.append(t("Uygulama Güncellemeleri bölümünde Tümünü Güncelle'ye basın ({0} uygulama).", pendingApps.count)) }

        let agents = Startup.scan().filter { !$0.disabled }
        let al = agents.count > 12 ? 2 : (agents.count > 6 ? 1 : 0)
        let vendors = Array(Set(agents.map { $0.vendor })).sorted().joined(separator: listSep)
        lines.append(HealthLine(level: al, area: t("Açılış"), text: t("{0} arka plan servisi ({1})", agents.count, vendors)))
        if al > 0 { recs.append(t("Açılış Servisleri bölümünden kullanmadığınız servisleri kapatın.")) }

        let hot = s.apps.sorted { $0.cpu > $1.cpu }.prefix(2).map { "\($0.name) \(pct($0.cpu))" }.joined(separator: listSep)
        let nl = s.apps.contains { $0.cpu > 100 && !AppState.ignoredCPU.contains($0.name) } ? 1 : 0
        lines.append(HealthLine(level: nl, area: t("Şu an"), text: hot + listSep + "Chrome \(mbs(s.chromeMB))"))
        if s.chromeMB / 1024 > c.chromeGBMax { recs.append(t("Chrome {0} RAM kullanıyor: kullanmadığınız sekmeleri kapatın.", mbs(s.chromeMB))) }

        let score = max(0, 100 - lines.reduce(0) { $0 + ($1.level == 1 ? 8 : ($1.level >= 2 ? 18 : 0)) })
        let verdict = score >= 90 ? t("Mükemmel") : (score >= 75 ? t("İyi") : (score >= 60 ? t("Orta") : t("Dikkat gerekli")))
        return HealthReport(date: Date(), score: score, verdict: verdict, lines: lines, recs: Array(recs.prefix(5)))
    }

    static func save(_ r: HealthReport) {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        try? r.text.write(to: Paths.reports.appendingPathComponent("rapor-\(df.string(from: r.date)).txt"), atomically: true, encoding: .utf8)
        Store.update { $0.lastFullScan = r.date; $0.lastScore = r.score }
    }
}
