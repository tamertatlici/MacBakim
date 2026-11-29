import SwiftUI
import AppKit

func levelColor(_ l: Int) -> Color { l >= 2 ? .red : (l == 1 ? .orange : .green) }

// MARK: - Ortak bileşenler
struct MetricCard: View {
    let title: String
    let value: String
    let sub: String
    let level: Int
    let fraction: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Circle().fill(levelColor(level)).frame(width: 8, height: 8)
            }
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
            if let f = fraction { ProgressView(value: min(max(f, 0), 1)).tint(levelColor(level)) }
            Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(levelColor(level).opacity(0.35), lineWidth: 1))
    }
}

struct Box<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

struct WarningsBox: View {
    let warnings: [Warn]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(warnings) { w in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(w.title).font(.headline)
                        Text(w.detail).font(.callout).foregroundStyle(.secondary)
                        Text(w.advice).font(.callout.bold())
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.10)))
    }
}

struct TopAppsBox: View {
    let title: String
    let apps: [AppUsage]
    let showMem: Bool
    var body: some View {
        Box(title) {
            ForEach(apps) { a in
                HStack {
                    Text(a.name).lineLimit(1)
                    Spacer()
                    Text(showMem ? mbs(a.memMB) : pct(a.cpu)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
    }
}

struct ScoreBadge: View {
    let score: Int
    let verdict: String
    var color: Color { score >= 90 ? .green : (score >= 75 ? .teal : (score >= 60 ? .orange : .red)) }
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(color.opacity(0.25), lineWidth: 6)
                Circle().trim(from: 0, to: CGFloat(score) / 100).stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round)).rotationEffect(.degrees(-90))
                Text("\(score)").font(.system(size: 18, weight: .bold, design: .rounded))
            }
            .frame(width: 54, height: 54)
            VStack(alignment: .leading) {
                Text(t("Sağlık skoru")).font(.caption).foregroundStyle(.secondary)
                Text(verdict).font(.headline).foregroundStyle(color)
            }
        }
    }
}

struct TaskCard<Content: View>: View {
    let icon: String
    let title: String
    let status: String
    let ok: Bool
    let content: Content
    init(icon: String, title: String, status: String, ok: Bool, @ViewBuilder content: () -> Content) {
        self.icon = icon; self.title = title; self.status = status; self.ok = ok; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: icon).font(.title2).frame(width: 30)
                Text(title).font(.title3.bold())
                Spacer()
                Text(status).font(.callout.bold()).foregroundStyle(ok ? Color.green : Color.orange)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

struct Header: View {
    let title: String
    let sub: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.largeTitle.bold())
            Text(sub).foregroundStyle(.secondary)
        }
    }
}

/// Seçili dile göre yön (Arapça sağdan sola) ve yerel ayar uygular; dil değişince tüm görünümü yeniler.
struct Localized: ViewModifier {
    let lang: String
    func body(content: Content) -> some View {
        let l = Lang(rawValue: lang) ?? .tr
        return content
            .environment(\.layoutDirection, l.isRTL ? .rightToLeft : .leftToRight)
            .environment(\.locale, l.locale)
            .id(lang)
    }
}

// MARK: - Ana pencere
struct MainView: View {
    @ObservedObject var st = AppState.shared
    @ObservedObject var upd = UpdatesModel.shared
    var body: some View {
        NavigationSplitView {
            List(selection: $st.section) {
                ForEach(Pane.allCases) { p in
                    Label(t(p.rawValue), systemImage: p.icon)
                        .badge(p == .alerts ? st.warnings.count : (p == .updates ? upd.pendingCount : 0))
                        .tag(p)
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
        } detail: {
            Group {
                switch st.section ?? .overview {
                case .overview: OverviewView()
                case .alerts: AlertsView()
                case .cleanup: CleanupView()
                case .updates: UpdatesView()
                case .apps: AppsView()
                case .startup: StartupView()
                case .tasks: TasksView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 940, minHeight: 640)
        .modifier(Localized(lang: st.config.language))
    }
}

struct OverviewView: View {
    @ObservedObject var st = AppState.shared
    let cols = [GridItem(.adaptive(minimum: 175), spacing: 12)]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 16) {
                    Header(title: t("Genel Bakış"), sub: st.sysInfo)
                    Spacer()
                    if let r = st.report { ScoreBadge(score: r.score, verdict: r.verdict) }
                    Button { st.runFullScan() } label: {
                        Label(st.scanning ? t("Taranıyor…") : t("Tam Tarama"), systemImage: "stethoscope")
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(st.scanning)
                }
                if !st.warnings.isEmpty { WarningsBox(warnings: st.warnings) }
                let s = st.snap
                let c = st.config
                LazyVGrid(columns: cols, spacing: 12) {
                    MetricCard(title: t("İşlemci"), value: pct(s.cpu), sub: t("Anlık toplam kullanım"), level: Levels.cpu(s), fraction: s.cpu / 100)
                    MetricCard(title: t("Bellek"), value: "\(gbs(s.memUsedGB)) / \(Int(s.memTotalGB.rounded())) GB",
                               sub: t("Baskı: {0}, boş {1}", s.pressureText, pct(Double(s.memFreePct))), level: Levels.mem(s, c), fraction: s.memPct / 100)
                    MetricCard(title: t("Takas (swap)"), value: gbs(s.swapUsedGB), sub: t("Yüksekse yeniden başlatın"),
                               level: Levels.swap(s, c), fraction: s.swapTotalGB > 0 ? s.swapUsedGB / s.swapTotalGB : 0)
                    MetricCard(title: t("Disk"), value: t("{0} boş", gbs(s.diskFreeGB)), sub: t("{0} diskin {1} boş", gbs(s.diskTotalGB), pct(s.diskFreePct)),
                               level: Levels.disk(s, c), fraction: 1 - s.diskFreePct / 100)
                    MetricCard(title: "Chrome", value: mbs(s.chromeMB),
                               sub: t("{0} işlem", s.chromeProcs) + (st.chromeTabs.map { t(", {0} sekme", $0) } ?? ""),
                               level: Levels.chrome(s, c), fraction: min(1, s.chromeMB / 1024 / c.chromeGBMax))
                    MetricCard(title: t("Açık kalma süresi"), value: t("{0} gün", Int(s.uptimeDays)), sub: t("Hatırlatma eşiği {0} gün", Int(c.uptimeDaysMax)),
                               level: Levels.uptime(s, c), fraction: nil)
                    if let b = s.batteryPct {
                        MetricCard(title: t("Pil"), value: pct(Double(b)), sub: s.charging ? t("Şarj oluyor") : t("Pilden çalışıyor"),
                                   level: b < 15 && !s.charging ? 1 : 0, fraction: Double(b) / 100)
                    }
                }
                if let r = st.report {
                    Box(t("Son tam tarama")) {
                        ForEach(r.lines) { l in
                            HStack(alignment: .top) {
                                Circle().fill(levelColor(l.level)).frame(width: 9, height: 9).padding(.top, 5)
                                Text(l.area).bold().frame(width: 90, alignment: .leading)
                                Text(l.text).foregroundStyle(.secondary)
                            }
                        }
                        if !r.recs.isEmpty {
                            Divider()
                            Text(t("Öneriler")).font(.subheadline.bold())
                            ForEach(Array(r.recs.enumerated()), id: \.offset) { i, rec in Text("\(i + 1). \(rec)") }
                        }
                    }
                }
                HStack(alignment: .top, spacing: 14) {
                    TopAppsBox(title: t("En çok RAM kullananlar"), apps: Array(s.apps.sorted { $0.memMB > $1.memMB }.prefix(6)), showMem: true)
                    TopAppsBox(title: t("En çok işlemci kullananlar"), apps: Array(s.apps.sorted { $0.cpu > $1.cpu }.prefix(6)), showMem: false)
                }
                HStack {
                    Button { Actions.restart() } label: { Label(t("Yeniden Başlat…"), systemImage: "arrow.clockwise") }
                    Button { st.section = .cleanup } label: { Label(t("Temizliğe Git"), systemImage: "trash") }
                    Button { st.section = .updates } label: { Label(t("Güncellemeler"), systemImage: "arrow.triangle.2.circlepath") }
                    Button { st.section = .tasks } label: { Label(t("Özel Görevler"), systemImage: "wrench.and.screwdriver") }
                }
            }
            .padding(24)
        }
        .onAppear { if st.report == nil && !st.scanning { st.runFullScan() } }
    }
}

// Ekranlar (Uyarılar, Temizlik, Güncellemeler, Uygulamalar, Açılış, Görevler) Screens.swift dosyasında.

struct SettingsView: View {
    @ObservedObject var st = AppState.shared
    var body: some View {
        Form {
            Section(t("Dil")) {
                Picker(t("Uygulama dili"), selection: $st.config.language) {
                    ForEach(Lang.allCases) { l in Text(l.title).tag(l.rawValue) }
                }
                .pickerStyle(.segmented)
            }
            Section(t("Uyarı eşikleri")) {
                Stepper(t("Tek uygulama işlemci sınırı: {0}", pct(st.config.cpuAppPct)), value: $st.config.cpuAppPct, in: 30...400, step: 10)
                Stepper(t("Bu kadar süre devam ederse uyar: {0} dk", Int(st.config.cpuSustainMin)), value: $st.config.cpuSustainMin, in: 1...30)
                Stepper(t("Boş bellek alt sınırı: {0}", pct(st.config.memFreePctMin)), value: $st.config.memFreePctMin, in: 5...50, step: 5)
                Stepper(t("Takas üst sınırı: {0}", gbs(st.config.swapGBMax)), value: $st.config.swapGBMax, in: 1...12, step: 0.5)
                Stepper(t("Chrome RAM üst sınırı: {0}", gbs(st.config.chromeGBMax)), value: $st.config.chromeGBMax, in: 1...12, step: 0.5)
                Stepper(t("Chrome sekme üst sınırı: {0}", Int(st.config.chromeTabsMax)), value: $st.config.chromeTabsMax, in: 5...200, step: 5)
                Stepper(t("Disk boş alan alt sınırı: {0}", pct(st.config.diskFreePctMin)), value: $st.config.diskFreePctMin, in: 5...50, step: 5)
                Stepper(t("Yeniden başlatma hatırlatması: {0} gün", Int(st.config.uptimeDaysMax)), value: $st.config.uptimeDaysMax, in: 3...60)
                Stepper(t("Aynı uyarıyı tekrarlama aralığı: {0} dk", Int(st.config.cooldownMin)), value: $st.config.cooldownMin, in: 10...720, step: 10)
                Stepper(t("Ölçüm aralığı: {0} sn", Int(st.config.intervalSec)), value: $st.config.intervalSec, in: 5...120, step: 5)
            }
            Section(t("Genel")) {
                Toggle(t("Bildirim gönder"), isOn: $st.config.notificationsOn)
                Toggle(t("Chrome sekme sayısını izle"), isOn: $st.config.chromeTabCheck)
                Toggle(t("Mac açılınca otomatik başlat"), isOn: $st.config.launchAtLogin)
                Button(t("Test bildirimi gönder")) { Notifier.shared.send(APP_NAME, t("Bildirimler çalışıyor.")) }
            }
            Section(t("Hakkında")) {
                LabeledContent(t("Sürüm"), value: APP_VERSION + (IS_INTEL ? " (Intel)" : " (Apple Silicon)"))
                LabeledContent(t("Son tam tarama"), value: Store.read().lastFullScan.map { agoText($0) } ?? t("Yapılmadı"))
                Button(t("Veri klasörünü Finder'da aç")) { NSWorkspace.shared.open(Paths.support) }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Menü çubuğu açılır penceresi
struct MiniRow: View {
    let label: String
    let value: String
    let frac: Double
    let level: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text(value).font(.caption.monospacedDigit()).foregroundStyle(levelColor(level))
            }
            ProgressView(value: min(max(frac, 0), 1)).tint(levelColor(level)).controlSize(.small)
        }
    }
}

struct MenuView: View {
    @ObservedObject var st = AppState.shared
    var body: some View {
        let s = st.snap
        let c = st.config
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "leaf.fill").foregroundStyle(.green)
                Text(APP_NAME).font(.headline)
                Spacer()
                Text(st.warnings.isEmpty ? t("Her şey yolunda") : t("{0} uyarı", st.warnings.count)).font(.caption.bold())
                    .foregroundStyle(st.warnings.isEmpty ? Color.green : Color.orange)
            }
            Divider()
            MiniRow(label: t("İşlemci"), value: pct(s.cpu), frac: s.cpu / 100, level: Levels.cpu(s))
            MiniRow(label: t("Bellek ({0})", s.pressureText), value: "\(gbs(s.memUsedGB)) / \(Int(s.memTotalGB.rounded())) GB", frac: s.memPct / 100, level: Levels.mem(s, c))
            MiniRow(label: t("Takas"), value: gbs(s.swapUsedGB), frac: s.swapTotalGB > 0 ? s.swapUsedGB / s.swapTotalGB : 0, level: Levels.swap(s, c))
            MiniRow(label: t("Disk boş"), value: "\(gbs(s.diskFreeGB)) (\(pct(s.diskFreePct)))", frac: 1 - s.diskFreePct / 100, level: Levels.disk(s, c))
            MiniRow(label: "Chrome", value: mbs(s.chromeMB) + (st.chromeTabs.map { t(", {0} sekme", $0) } ?? ""),
                    frac: min(1, s.chromeMB / 1024 / c.chromeGBMax), level: Levels.chrome(s, c))
            HStack {
                Text(t("Açık kalma süresi")).font(.caption)
                Spacer()
                Text(t("{0} gün", Int(s.uptimeDays))).font(.caption.monospacedDigit()).foregroundStyle(levelColor(Levels.uptime(s, c)))
            }
            if !st.warnings.isEmpty {
                Divider()
                ForEach(st.warnings.prefix(3)) { w in
                    VStack(alignment: .leading, spacing: 2) {
                        Label(w.title, systemImage: "exclamationmark.triangle.fill").font(.caption.bold()).foregroundStyle(.orange)
                        Text(w.advice).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            HStack {
                Button(t("MacBakım'ı Aç")) { (NSApp.delegate as? AppDelegate)?.showMainWindow(.overview) }.buttonStyle(.borderedProminent)
                Button(t("Güncellemeler")) { (NSApp.delegate as? AppDelegate)?.showMainWindow(.updates) }
                Spacer()
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help(t("MacBakım'dan çık"))
            }
        }
        .padding(14)
        .frame(width: 330)
        .modifier(Localized(lang: st.config.language))
    }
}
