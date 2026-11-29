import SwiftUI
import AppKit

// Komut satırı araçlarında SwiftUI @State kullanılamadığı için ekran durumları kalıcı modellerde tutulur.

// MARK: - Uyarılar
struct AlertsView: View {
    @ObservedObject var st = AppState.shared
    var body: some View {
        let history = Log.tail(Paths.alertsLog, 200)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Header(title: t("Uyarılar"), sub: t("MacBakım arka planda sürekli ölçer, aşırı yük olunca bildirim gönderir."))
                if st.warnings.isEmpty {
                    Label(t("Şu an aşırı yüklenme yok."), systemImage: "checkmark.seal.fill").foregroundStyle(.green).font(.title3)
                } else {
                    WarningsBox(warnings: st.warnings)
                }
                Box(t("Geçmiş")) {
                    if history.isEmpty { Text(t("Henüz uyarı kaydı yok.")).foregroundStyle(.secondary) }
                    ForEach(Array(history.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
            .padding(24)
        }
    }
}

// MARK: - Temizlik
final class CleanupModel: ObservableObject {
    static let shared = CleanupModel()
    @Published var items: [CleanItem] = []
    @Published var busy = false
    @Published var scanned = false
    @Published var confirmTrash = false
    @Published var confirmEmpty = false
    @Published var message = ""
    var selected: [CleanItem] { items.filter { $0.selected } }
    var selectedBytes: Int64 { selected.reduce(0) { $0 + $1.bytes } }

    func scan() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Cleaner.scan()
            DispatchQueue.main.async { self.items = r; self.busy = false; self.scanned = true }
        }
    }
    func trash() {
        let urls = selected.map { $0.url }
        let total = selectedBytes
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Cleaner.trash(urls)
            DispatchQueue.main.async {
                self.busy = false
                self.items.removeAll { r.done.contains($0.url) }
                self.message = t("{0} öğe Çöp Kutusu'na taşındı (yaklaşık {1}).", r.done.count, bytesStr(total))
                    + (r.failed.isEmpty ? "" : " " + t("Taşınamayanlar: {0}", r.failed.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")))
            }
        }
    }
    func emptyTrash() {
        DispatchQueue.global().async {
            let ok = Cleaner.emptyTrash()
            DispatchQueue.main.async {
                self.message = ok ? t("Çöp Kutusu boşaltıldı.") : t("Çöp Kutusu boşaltılamadı. Finder için izin vermeniz gerekebilir.")
            }
        }
    }
}

struct CleanupView: View {
    @ObservedObject var m = CleanupModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Header(title: t("Temizlik"), sub: t("Hiçbir şey silinmez, Çöp Kutusu'na taşınır. Boşaltana kadar geri alabilirsiniz."))
                Spacer()
                if m.busy { ProgressView().controlSize(.small) }
                Button { m.scan() } label: { Label(t("Yeniden Tara"), systemImage: "magnifyingglass") }.disabled(m.busy)
            }
            if m.scanned && m.items.isEmpty { Text(t("Temizlenecek önemli bir şey bulunamadı.")).foregroundStyle(.secondary) }
            List {
                ForEach($m.items) { $it in
                    HStack(alignment: .top, spacing: 10) {
                        Toggle("", isOn: $it.selected).labelsHidden()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(it.url.lastPathComponent).font(.headline).lineLimit(1)
                            Text("\(it.category): \(it.reason)").font(.caption).foregroundStyle(.secondary)
                            Text(tilde(it.url.deletingLastPathComponent().path)).font(.caption2).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Text(bytesStr(it.bytes)).monospacedDigit()
                        Button { NSWorkspace.shared.activateFileViewerSelecting([it.url]) } label: { Image(systemName: "magnifyingglass.circle") }
                            .buttonStyle(.borderless).help(t("Finder'da göster"))
                    }
                    .padding(.vertical, 3)
                }
            }
            .frame(minHeight: 300)
            HStack {
                Text(t("Seçili: {0} öğe, {1}", m.selected.count, bytesStr(m.selectedBytes))).font(.headline)
                Spacer()
                Button(t("Çöp Kutusu'nu Boşalt…")) { m.confirmEmpty = true }
                Button(t("Seçilenleri Çöp Kutusu'na Taşı")) { m.confirmTrash = true }
                    .buttonStyle(.borderedProminent).disabled(m.selected.isEmpty || m.busy)
            }
            if !m.message.isEmpty { Text(m.message).foregroundStyle(.secondary) }
        }
        .padding(24)
        .alert(t("Seçilen {0} öğe Çöp Kutusu'na taşınsın mı?", m.selected.count), isPresented: $m.confirmTrash) {
            Button(t("Taşı"), role: .destructive) { m.trash() }
            Button(t("Vazgeç"), role: .cancel) {}
        } message: { Text(t("Toplam {0}. Çöp Kutusu'nu boşaltana kadar geri alabilirsiniz.", bytesStr(m.selectedBytes))) }
        .alert(t("Çöp Kutusu kalıcı olarak boşaltılsın mı?"), isPresented: $m.confirmEmpty) {
            Button(t("Boşalt"), role: .destructive) { m.emptyTrash() }
            Button(t("Vazgeç"), role: .cancel) {}
        } message: { Text(t("Bu işlem geri alınamaz. Çöp Kutusu'ndaki her şey silinir.")) }
        .onAppear { if !m.scanned { m.scan() } }
    }
}

// MARK: - Uygulama güncellemeleri
final class UpdatesModel: ObservableObject {
    static let shared = UpdatesModel()
    @Published var items: [AppUpdate] = []
    @Published var busy = false
    @Published var scanned = false
    @Published var working: String? = nil
    @Published var message = ""
    @Published var macOS = Store.read().updateSummary ?? ""
    var pending: [AppUpdate] { items.filter { $0.hasUpdate } }
    var pendingCount: Int { scanned ? pending.count : (Store.read().appUpdatesPending?.count ?? 0) }

    func scan() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = AppUpdates.scan()
            let u = Updates.check()
            Store.update { $0.lastUpdateCheck = Date(); $0.updateSummary = u }
            DispatchQueue.main.async {
                self.items = r
                self.macOS = u
                self.busy = false
                self.scanned = true
                if r.allSatisfy({ !$0.hasUpdate }) { AppState.shared.clearExtra("appupdates") }
            }
        }
    }

    func update(_ a: AppUpdate) {
        working = a.id
        DispatchQueue.global(qos: .userInitiated).async {
            let msg = AppUpdates.update(a)
            DispatchQueue.main.async {
                self.working = nil
                self.message = "\(a.name): \(msg)"
                self.scan()
            }
        }
    }

    func updateAll() {
        let list = pending
        guard !list.isEmpty || Updates.hasUpdate(macOS) else { return }
        working = "all"
        let mac = macOS
        DispatchQueue.global(qos: .userInitiated).async {
            var lines: [String] = []
            if list.contains(where: { $0.source == .appStore }) {
                DispatchQueue.main.async { Actions.openAppStoreUpdates() }
                lines.append(t("App Store açıldı: orada Tümünü Güncelle'ye basın."))
            }
            if list.contains(where: { $0.source == .chrome }) {
                DispatchQueue.main.async { ChromeInfo.openPage("chrome://settings/help") }
                lines.append(t("Chrome güncellemeyi başlattı."))
            }
            for a in list where a.source != .appStore && a.source != .chrome {
                lines.append("\(a.name): \(AppUpdates.update(a))")
            }
            if Updates.hasUpdate(mac) {
                DispatchQueue.main.async { Actions.openSoftwareUpdate() }
                lines.append(t("macOS güncellemesi için Yazılım Güncelleme açıldı."))
            }
            DispatchQueue.main.async {
                self.working = nil
                self.message = lines.joined(separator: "\n")
                self.scan()
            }
        }
    }
}

struct UpdatesView: View {
    @ObservedObject var m = UpdatesModel.shared
    func color(_ a: AppUpdate) -> Color { a.hasUpdate ? .orange : (a.latest != nil ? .green : .secondary) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Header(title: t("Uygulama Güncellemeleri"), sub: t("Yüklü uygulamaların güncel olup olmadığı. MacBakım her gün kendisi de kontrol eder."))
                Spacer()
                if m.busy || m.working != nil { ProgressView().controlSize(.small) }
                Button { m.scan() } label: { Label(t("Yeniden Kontrol Et"), systemImage: "arrow.clockwise") }.disabled(m.busy || m.working != nil)
                Button { m.updateAll() } label: { Label(t("Tümünü Güncelle"), systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(.borderedProminent)
                    .disabled(m.busy || m.working != nil || (m.pending.isEmpty && !Updates.hasUpdate(m.macOS)))
            }
            HStack(spacing: 8) {
                Image(systemName: "applelogo")
                Text("macOS: \(Updates.display(m.macOS))").font(.callout)
                Spacer()
                Text(t("{0} uygulamada güncelleme var", m.pending.count)).font(.callout.bold())
                    .foregroundStyle(m.pending.isEmpty ? Color.green : Color.orange)
            }
            if m.busy && !m.scanned { Text(t("Uygulamalar kontrol ediliyor, birkaç saniye sürebilir…")).foregroundStyle(.secondary) }
            List(m.items) { a in
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: a.url.path)).resizable().frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.name).font(.headline)
                        Text("\(t(a.source.rawValue)) · \(t(a.note))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(t("Yüklü: {0}", a.installed)).font(.caption.monospacedDigit())
                        if let l = a.latest { Text(t("Son sürüm: {0}", l)).font(.caption.monospacedDigit()).foregroundStyle(color(a)) }
                    }
                    if a.hasUpdate {
                        Button(m.working == a.id ? t("Güncelleniyor…") : t("Güncelle")) { m.update(a) }
                            .buttonStyle(.borderedProminent).disabled(m.working != nil)
                    } else if a.latest != nil {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
                .padding(.vertical, 2)
            }
            if !m.message.isEmpty { Text(m.message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(24)
        .onAppear { if !m.scanned { m.scan() } }
    }
}

// MARK: - Unutulan uygulamalar
final class AppsModel: ObservableObject {
    static let shared = AppsModel()
    @Published var apps: [AppEntry] = []
    @Published var busy = false
    @Published var scanned = false
    @Published var pending: AppEntry? = nil
    @Published var message = ""

    func scan() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = AppScanner.scan()
            DispatchQueue.main.async { self.apps = r; self.busy = false; self.scanned = true }
        }
    }
    func remove(_ a: AppEntry) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Cleaner.trash([a.url])
            DispatchQueue.main.async {
                if r.done.isEmpty { self.message = t("{0} taşınamadı.", a.name) }
                else { self.message = t("{0} Çöp Kutusu'na taşındı.", a.name); self.apps.removeAll { $0.id == a.id } }
            }
        }
    }
}

struct AppsView: View {
    @ObservedObject var m = AppsModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Header(title: t("Unutulan Uygulamalar"), sub: t("90 gündür açılmamış uygulamalar. Kaldırdıklarınız Çöp Kutusu'na gider."))
                Spacer()
                if m.busy { ProgressView().controlSize(.small) }
                Button { m.scan() } label: { Label(t("Yeniden Tara"), systemImage: "magnifyingglass") }.disabled(m.busy)
            }
            if m.scanned && m.apps.isEmpty { Text(t("Unutulmuş uygulama yok.")).foregroundStyle(.secondary) }
            List(m.apps) { a in
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: a.url.path)).resizable().frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.name).font(.headline)
                        Text(t("Son kullanım: {0}", agoText(a.lastUsed))).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(bytesStr(a.bytes)).monospacedDigit()
                    Button(t("Kaldır…")) { m.pending = a }
                }
                .padding(.vertical, 2)
            }
            if !m.message.isEmpty { Text(m.message).foregroundStyle(.secondary) }
        }
        .padding(24)
        .alert(t("Uygulama Çöp Kutusu'na taşınsın mı?"),
               isPresented: Binding(get: { m.pending != nil }, set: { if !$0 { m.pending = nil } }), presenting: m.pending) { a in
            Button(t("Kaldır"), role: .destructive) { m.remove(a) }
            Button(t("Vazgeç"), role: .cancel) {}
        } message: { a in Text(t("{0} ({1}). Gerekirse sistem şifrenizi isteyebilir.", a.name, bytesStr(a.bytes))) }
        .onAppear { if !m.scanned { m.scan() } }
    }
}

// MARK: - Açılış servisleri
final class StartupModel: ObservableObject {
    static let shared = StartupModel()
    @Published var items: [AgentItem] = []
    @Published var message = ""
    func load() { items = Startup.scan() }
    func toggle(_ a: AgentItem) {
        let done = a.disabled ? t("{0} servisi geri açıldı.", a.vendor) : t("{0} servisi kapatıldı.", a.vendor)
        if a.isSystem {
            let r = Startup.setSystem(a, enabled: a.disabled)
            message = r.ok ? done : r.out
        } else {
            let e = Startup.setUser(a, enabled: a.disabled)
            message = e ?? done
        }
        load()
    }
}

struct StartupView: View {
    @ObservedObject var m = StartupModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Header(title: t("Açılış Servisleri"), sub: t("Mac açılınca arka planda çalışan üçüncü taraf servisler. Kapattıklarınız saklanır, geri açabilirsiniz."))
                Spacer()
                Button(t("Sistem Ayarları'nda Aç")) { Actions.openLoginItems() }
                Button { m.load() } label: { Image(systemName: "arrow.clockwise") }
            }
            List(m.items) { a in
                HStack(spacing: 10) {
                    Image(systemName: a.disabled ? "pause.circle" : "play.circle.fill")
                        .foregroundStyle(a.disabled ? Color.secondary : Color.green).font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.vendor).font(.headline)
                        Text(Startup.describe(a.label)).font(.callout)
                        Text("\(a.label) · \(t(a.scope))" + (a.isSystem ? " · " + t("yönetici onayı gerekir") : "")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(a.disabled ? t("Geri Aç") : t("Kapat")) { m.toggle(a) }
                }
                .padding(.vertical, 2)
            }
            if !m.message.isEmpty { Text(m.message).foregroundStyle(.secondary) }
        }
        .padding(24)
        .onAppear { m.load() }
    }
}

// MARK: - Özel görevler
final class TasksModel: ObservableObject {
    static let shared = TasksModel()
    @Published var msPlan: MSPlan? = nil
    @Published var showMS = false
    @Published var msRunning = false
    @Published var msLog = ""
    @Published var adobeActive = true
    @Published var adobeInstalled = true
    @Published var memSaver: Bool? = nil
    @Published var updateText = ""
    @Published var checking = false
    @Published var message = ""

    var msStatus: String {
        guard let p = msPlan else { return t("Kontrol ediliyor…") }
        return p.isEmpty ? t("Tamamen kaldırıldı") : t("{0} kalıntı var", p.count)
    }

    func reload() {
        updateText = Store.read().updateSummary ?? ""
        memSaver = ChromeInfo.memorySaverOn()
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Microsoft.plan()
            let a = Adobe.isUpdaterActive
            let i = Adobe.isInstalled
            DispatchQueue.main.async { self.msPlan = p; self.adobeActive = a; self.adobeInstalled = i }
        }
    }

    func adobe(enable: Bool) {
        let r = enable ? Adobe.restore() : Adobe.disable()
        message = r.ok ? (enable ? t("Adobe güncellemeleri geri açıldı.") : t("Adobe otomatik güncellemesi durduruldu.")) : r.out
        reload()
    }

    func checkUpdates() {
        checking = true
        DispatchQueue.global().async {
            let u = Updates.check()
            Store.update { $0.lastUpdateCheck = Date(); $0.updateSummary = u }
            DispatchQueue.main.async { self.updateText = u; self.checking = false }
        }
    }

    func openMS() { msLog = ""; showMS = true }

    func runMS() {
        guard let plan = msPlan else { return }
        msRunning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Microsoft.removeUser(plan)
            DispatchQueue.main.async {
                var msg = t("{0} kullanıcı öğesi Çöp Kutusu'na taşındı.", r.done)
                if !plan.system.isEmpty || !plan.receipts.isEmpty || !r.failed.isEmpty {
                    let a = Shell.runAsAdmin(Microsoft.adminScript(plan, extra: r.failed),
                                             prompt: t("MacBakım, Microsoft 365 sistem dosyalarını kaldırmak için yönetici onayı istiyor."))
                    msg += " " + (a.ok ? t("Uygulamalar, sistem dosyaları ve kurulum kayıtları da kaldırıldı.") : t("Sistem dosyaları kaldırılamadı: {0}", a.out))
                    if a.ok { Store.update { $0.microsoftRemovedAt = Date() } }
                } else {
                    Store.update { $0.microsoftRemovedAt = Date() }
                }
                Log.action("Microsoft 365: \(msg)")
                self.msLog = msg
                self.message = msg
                self.msRunning = false
                self.reload()
            }
        }
    }
}

struct TasksView: View {
    @ObservedObject var st = AppState.shared
    @ObservedObject var m = TasksModel.shared
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Header(title: t("Özel Görevler"), sub: t("Tamer için hazırlanmış bakım işleri."))
                TaskCard(icon: "xmark.bin", title: "Microsoft 365", status: m.msStatus, ok: m.msPlan?.isEmpty ?? false) {
                    Text(t("Office uygulamalarını, Teams'i, Microsoft AutoUpdate'i ve tüm kalıntıları kaldırır. Böylece güncelleme isteği de kalmaz. Belgeleriniz silinmez, her şey önce Çöp Kutusu'na gider."))
                        .font(.callout).foregroundStyle(.secondary)
                    Button(t("Planı Göster ve Kaldır…")) { m.openMS() }.buttonStyle(.borderedProminent).disabled(m.msPlan == nil)
                }
                TaskCard(icon: "doc.richtext", title: t("Adobe Acrobat güncellemeleri"),
                         status: !m.adobeInstalled ? t("Acrobat kurulu değil") : (m.adobeActive ? t("Otomatik güncelleme açık") : t("Durduruldu")),
                         ok: !m.adobeActive) {
                    Text(t("Acrobat'ın arka planda çalışan güncelleyicisini (ARMDC) kapatır ve Acrobat içindeki güncelleme denetimini kilitler. Acrobat çalışmaya devam eder. İstediğiniz zaman geri açabilirsiniz."))
                        .font(.callout).foregroundStyle(.secondary)
                    if m.adobeActive {
                        Button(t("Güncellemeyi Durdur")) { m.adobe(enable: false) }.buttonStyle(.borderedProminent)
                    } else {
                        Button(t("Güncellemeyi Geri Aç")) { m.adobe(enable: true) }
                    }
                }
                TaskCard(icon: "globe", title: "Chrome",
                         status: m.memSaver == true ? t("Bellek Tasarrufu açık") : (m.memSaver == false ? t("Bellek Tasarrufu kapalı") : t("Ayar sayfasından kontrol edin")),
                         ok: m.memSaver == true) {
                    Text(t("Şu an {0} RAM, {1} işlem", mbs(st.snap.chromeMB), st.snap.chromeProcs) + (st.chromeTabs.map { t(", {0} sekme", $0) } ?? "")
                         + ". " + t("Bellek Tasarrufu açıkken Chrome kullanmadığınız sekmeleri uyutur. Ayar sayfasında \"Maksimum\" seçerseniz en çok tasarruf edilir."))
                        .font(.callout).foregroundStyle(.secondary)
                    Button(t("Chrome Performans Ayarlarını Aç")) { ChromeInfo.openPerformanceSettings() }
                }
                TaskCard(icon: "arrow.down.circle", title: t("macOS güncellemeleri"), status: Updates.display(m.updateText), ok: m.updateText == "macOS güncel") {
                    HStack {
                        Button(m.checking ? t("Kontrol ediliyor…") : t("Şimdi Kontrol Et")) { m.checkUpdates() }.disabled(m.checking)
                        Button(t("Yazılım Güncelleme'yi Aç")) { Actions.openSoftwareUpdate() }
                    }
                }
                TaskCard(icon: "arrow.clockwise", title: t("Yeniden başlatma"), status: t("{0} gündür açık", Int(st.snap.uptimeDays)),
                         ok: st.snap.uptimeDays <= st.config.uptimeDaysMax) {
                    Text(t("Takas alanında {0} var. Yeniden başlatmak belleği temizler ve bekleyen güncellemeleri uygular.", gbs(st.snap.swapUsedGB)))
                        .font(.callout).foregroundStyle(.secondary)
                    Button(t("Yeniden Başlat…")) { Actions.restart() }
                }
                if !m.message.isEmpty { Text(m.message).font(.callout.bold()) }
            }
            .padding(24)
        }
        .sheet(isPresented: $m.showMS) { MSPlanSheet().modifier(Localized(lang: AppState.shared.config.language)) }
        .onAppear { m.reload() }
    }
}

struct MSPlanSheet: View {
    @ObservedObject var m = TasksModel.shared
    var body: some View {
        let plan = m.msPlan ?? MSPlan()
        VStack(alignment: .leading, spacing: 12) {
            Text(t("Microsoft 365'i Tamamen Kaldır")).font(.title2.bold())
            if plan.isEmpty {
                Label(t("Microsoft 365'ten geriye bir şey kalmamış."), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            } else {
                Text(t("Aşağıdakiler Çöp Kutusu'na taşınacak. Sistem dosyaları için macOS yönetici şifrenizi isteyecek. İndirilenler ve Masaüstü'ndeki belgeleriniz etkilenmez."))
                    .font(.callout).foregroundStyle(.secondary)
                List {
                    if !plan.running.isEmpty {
                        Section(t("Kapatılacak uygulamalar")) { ForEach(plan.running, id: \.self) { Text($0) } }
                    }
                    Section(t("Uygulamalar ve sistem dosyaları ({0})", plan.system.count)) {
                        ForEach(plan.system, id: \.self) { Text(tilde($0)).font(.caption.monospaced()) }
                    }
                    Section(t("Kullanıcı kalıntıları ({0})", plan.user.count)) {
                        ForEach(plan.user, id: \.self) { Text(tilde($0)).font(.caption.monospaced()) }
                    }
                    Section(t("Kurulum kayıtları ({0})", plan.receipts.count)) {
                        ForEach(plan.receipts, id: \.self) { Text($0).font(.caption.monospaced()) }
                    }
                }
                .frame(minHeight: 340)
            }
            if !m.msLog.isEmpty { Text(m.msLog).font(.callout.bold()) }
            HStack {
                Spacer()
                Button(t("Kapat")) { m.showMS = false }
                if !plan.isEmpty && m.msLog.isEmpty {
                    Button(m.msRunning ? t("Kaldırılıyor…") : t("Kaldır")) { m.runMS() }
                        .buttonStyle(.borderedProminent).tint(.red).disabled(m.msRunning)
                }
            }
        }
        .padding(20)
        .frame(width: 680)
    }
}
