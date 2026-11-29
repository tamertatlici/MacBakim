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
                Header(title: "Uyarılar", sub: "MacBakım arka planda sürekli ölçer, aşırı yük olunca bildirim gönderir.")
                if st.warnings.isEmpty {
                    Label("Şu an aşırı yüklenme yok.", systemImage: "checkmark.seal.fill").foregroundStyle(.green).font(.title3)
                } else {
                    WarningsBox(warnings: st.warnings)
                }
                Box("Geçmiş") {
                    if history.isEmpty { Text("Henüz uyarı kaydı yok.").foregroundStyle(.secondary) }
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
                self.message = "\(r.done.count) öğe Çöp Kutusu'na taşındı (yaklaşık \(bytesStr(total)))."
                    + (r.failed.isEmpty ? "" : " Taşınamayanlar: " + r.failed.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
            }
        }
    }
    func emptyTrash() {
        DispatchQueue.global().async {
            let ok = Cleaner.emptyTrash()
            DispatchQueue.main.async {
                self.message = ok ? "Çöp Kutusu boşaltıldı." : "Çöp Kutusu boşaltılamadı. Finder için izin vermeniz gerekebilir."
            }
        }
    }
}

struct CleanupView: View {
    @ObservedObject var m = CleanupModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Header(title: "Temizlik", sub: "Hiçbir şey silinmez, Çöp Kutusu'na taşınır. Boşaltana kadar geri alabilirsiniz.")
                Spacer()
                if m.busy { ProgressView().controlSize(.small) }
                Button { m.scan() } label: { Label("Yeniden Tara", systemImage: "magnifyingglass") }.disabled(m.busy)
            }
            if m.scanned && m.items.isEmpty { Text("Temizlenecek önemli bir şey bulunamadı.").foregroundStyle(.secondary) }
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
                            .buttonStyle(.borderless).help("Finder'da göster")
                    }
                    .padding(.vertical, 3)
                }
            }
            .frame(minHeight: 300)
            HStack {
                Text("Seçili: \(m.selected.count) öğe, \(bytesStr(m.selectedBytes))").font(.headline)
                Spacer()
                Button("Çöp Kutusu'nu Boşalt…") { m.confirmEmpty = true }
                Button("Seçilenleri Çöp Kutusu'na Taşı") { m.confirmTrash = true }
                    .buttonStyle(.borderedProminent).disabled(m.selected.isEmpty || m.busy)
            }
            if !m.message.isEmpty { Text(m.message).foregroundStyle(.secondary) }
        }
        .padding(24)
        .alert("Seçilen \(m.selected.count) öğe Çöp Kutusu'na taşınsın mı?", isPresented: $m.confirmTrash) {
            Button("Taşı", role: .destructive) { m.trash() }
            Button("Vazgeç", role: .cancel) {}
        } message: { Text("Toplam \(bytesStr(m.selectedBytes)). Çöp Kutusu'nu boşaltana kadar geri alabilirsiniz.") }
        .alert("Çöp Kutusu kalıcı olarak boşaltılsın mı?", isPresented: $m.confirmEmpty) {
            Button("Boşalt", role: .destructive) { m.emptyTrash() }
            Button("Vazgeç", role: .cancel) {}
        } message: { Text("Bu işlem geri alınamaz. Çöp Kutusu'ndaki her şey silinir.") }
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
    @Published var macOS = Store.read().updateSummary ?? "Henüz kontrol edilmedi"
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
        guard !list.isEmpty || macOS.hasPrefix("Güncelleme var") else { return }
        working = "all"
        let mac = macOS
        DispatchQueue.global(qos: .userInitiated).async {
            var lines: [String] = []
            if list.contains(where: { $0.source == .appStore }) {
                DispatchQueue.main.async { Actions.openAppStoreUpdates() }
                lines.append("App Store açıldı: orada Tümünü Güncelle'ye basın.")
            }
            if list.contains(where: { $0.source == .chrome }) {
                DispatchQueue.main.async { ChromeInfo.openPage("chrome://settings/help") }
                lines.append("Chrome güncellemeyi başlattı.")
            }
            for a in list where a.source != .appStore && a.source != .chrome {
                lines.append("\(a.name): \(AppUpdates.update(a))")
            }
            if mac.hasPrefix("Güncelleme var") {
                DispatchQueue.main.async { Actions.openSoftwareUpdate() }
                lines.append("macOS güncellemesi için Yazılım Güncelleme açıldı.")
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
                Header(title: "Uygulama Güncellemeleri", sub: "Yüklü uygulamaların güncel olup olmadığı. MacBakım her gün kendisi de kontrol eder.")
                Spacer()
                if m.busy || m.working != nil { ProgressView().controlSize(.small) }
                Button { m.scan() } label: { Label("Yeniden Kontrol Et", systemImage: "arrow.clockwise") }.disabled(m.busy || m.working != nil)
                Button { m.updateAll() } label: { Label("Tümünü Güncelle", systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(.borderedProminent)
                    .disabled(m.busy || m.working != nil || (m.pending.isEmpty && !m.macOS.hasPrefix("Güncelleme var")))
            }
            HStack(spacing: 8) {
                Image(systemName: "applelogo")
                Text("macOS: \(m.macOS)").font(.callout)
                Spacer()
                Text("\(m.pending.count) uygulamada güncelleme var").font(.callout.bold())
                    .foregroundStyle(m.pending.isEmpty ? Color.green : Color.orange)
            }
            if m.busy && !m.scanned { Text("Uygulamalar kontrol ediliyor, birkaç saniye sürebilir…").foregroundStyle(.secondary) }
            List(m.items) { a in
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: a.url.path)).resizable().frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.name).font(.headline)
                        Text("\(a.source.rawValue) · \(a.note)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Yüklü: \(a.installed)").font(.caption.monospacedDigit())
                        if let l = a.latest { Text("Son sürüm: \(l)").font(.caption.monospacedDigit()).foregroundStyle(color(a)) }
                    }
                    if a.hasUpdate {
                        Button(m.working == a.id ? "Güncelleniyor…" : "Güncelle") { m.update(a) }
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
                if r.done.isEmpty { self.message = "\(a.name) taşınamadı." }
                else { self.message = "\(a.name) Çöp Kutusu'na taşındı."; self.apps.removeAll { $0.id == a.id } }
            }
        }
    }
}

struct AppsView: View {
    @ObservedObject var m = AppsModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Header(title: "Unutulan Uygulamalar", sub: "90 gündür açılmamış uygulamalar. Kaldırdıklarınız Çöp Kutusu'na gider.")
                Spacer()
                if m.busy { ProgressView().controlSize(.small) }
                Button { m.scan() } label: { Label("Yeniden Tara", systemImage: "magnifyingglass") }.disabled(m.busy)
            }
            if m.scanned && m.apps.isEmpty { Text("Unutulmuş uygulama yok.").foregroundStyle(.secondary) }
            List(m.apps) { a in
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: a.url.path)).resizable().frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.name).font(.headline)
                        Text("Son kullanım: \(agoText(a.lastUsed))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(bytesStr(a.bytes)).monospacedDigit()
                    Button("Kaldır…") { m.pending = a }
                }
                .padding(.vertical, 2)
            }
            if !m.message.isEmpty { Text(m.message).foregroundStyle(.secondary) }
        }
        .padding(24)
        .alert("Uygulama Çöp Kutusu'na taşınsın mı?",
               isPresented: Binding(get: { m.pending != nil }, set: { if !$0 { m.pending = nil } }), presenting: m.pending) { a in
            Button("Kaldır", role: .destructive) { m.remove(a) }
            Button("Vazgeç", role: .cancel) {}
        } message: { a in Text("\(a.name) (\(bytesStr(a.bytes))). Gerekirse sistem şifrenizi isteyebilir.") }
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
        if a.isSystem {
            let r = Startup.setSystem(a, enabled: a.disabled)
            message = r.ok ? "\(a.vendor) servisi \(a.disabled ? "geri açıldı" : "kapatıldı")." : r.out
        } else {
            let e = Startup.setUser(a, enabled: a.disabled)
            message = e ?? "\(a.vendor) servisi \(a.disabled ? "geri açıldı" : "kapatıldı")."
        }
        load()
    }
}

struct StartupView: View {
    @ObservedObject var m = StartupModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Header(title: "Açılış Servisleri", sub: "Mac açılınca arka planda çalışan üçüncü taraf servisler. Kapattıklarınız saklanır, geri açabilirsiniz.")
                Spacer()
                Button("Sistem Ayarları'nda Aç") { Actions.openLoginItems() }
                Button { m.load() } label: { Image(systemName: "arrow.clockwise") }
            }
            List(m.items) { a in
                HStack(spacing: 10) {
                    Image(systemName: a.disabled ? "pause.circle" : "play.circle.fill")
                        .foregroundStyle(a.disabled ? Color.secondary : Color.green).font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.vendor).font(.headline)
                        Text(Startup.describe(a.label)).font(.callout)
                        Text("\(a.label) · \(a.scope)\(a.isSystem ? " · yönetici onayı gerekir" : "")").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(a.disabled ? "Geri Aç" : "Kapat") { m.toggle(a) }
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
    @Published var updateText = "Henüz kontrol edilmedi"
    @Published var checking = false
    @Published var message = ""

    var msStatus: String {
        guard let p = msPlan else { return "Kontrol ediliyor…" }
        return p.isEmpty ? "Tamamen kaldırıldı" : "\(p.count) kalıntı var"
    }

    func reload() {
        updateText = Store.read().updateSummary ?? "Henüz kontrol edilmedi"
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
        message = r.ok ? (enable ? "Adobe güncellemeleri geri açıldı." : "Adobe otomatik güncellemesi durduruldu.") : r.out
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
                var msg = "\(r.done) kullanıcı öğesi Çöp Kutusu'na taşındı."
                if !plan.system.isEmpty || !plan.receipts.isEmpty || !r.failed.isEmpty {
                    let a = Shell.runAsAdmin(Microsoft.adminScript(plan, extra: r.failed),
                                             prompt: "MacBakım, Microsoft 365 sistem dosyalarını kaldırmak için yönetici onayı istiyor.")
                    msg += a.ok ? " Uygulamalar, sistem dosyaları ve kurulum kayıtları da kaldırıldı." : " Sistem dosyaları kaldırılamadı: \(a.out)"
                    if a.ok { Store.update { $0.microsoftRemovedAt = Date() } }
                } else {
                    Store.update { $0.microsoftRemovedAt = Date() }
                }
                Log.action("Microsoft 365 kaldırma: \(msg)")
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
                Header(title: "Özel Görevler", sub: "Tamer için hazırlanmış bakım işleri.")
                TaskCard(icon: "xmark.bin", title: "Microsoft 365", status: m.msStatus, ok: m.msPlan?.isEmpty ?? false) {
                    Text("Office uygulamalarını, Teams'i, Microsoft AutoUpdate'i ve tüm kalıntıları kaldırır. Böylece güncelleme isteği de kalmaz. Belgeleriniz silinmez, her şey önce Çöp Kutusu'na gider.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Planı Göster ve Kaldır…") { m.openMS() }.buttonStyle(.borderedProminent).disabled(m.msPlan == nil)
                }
                TaskCard(icon: "doc.richtext", title: "Adobe Acrobat güncellemeleri",
                         status: !m.adobeInstalled ? "Acrobat kurulu değil" : (m.adobeActive ? "Otomatik güncelleme açık" : "Durduruldu"),
                         ok: !m.adobeActive) {
                    Text("Acrobat'ın arka planda çalışan güncelleyicisini (ARMDC) kapatır ve Acrobat içindeki güncelleme denetimini kilitler. Acrobat çalışmaya devam eder. İstediğiniz zaman geri açabilirsiniz.")
                        .font(.callout).foregroundStyle(.secondary)
                    if m.adobeActive {
                        Button("Güncellemeyi Durdur") { m.adobe(enable: false) }.buttonStyle(.borderedProminent)
                    } else {
                        Button("Güncellemeyi Geri Aç") { m.adobe(enable: true) }
                    }
                }
                TaskCard(icon: "globe", title: "Chrome",
                         status: m.memSaver == true ? "Bellek Tasarrufu açık" : (m.memSaver == false ? "Bellek Tasarrufu kapalı" : "Ayar sayfasından kontrol edin"),
                         ok: m.memSaver == true) {
                    Text("Şu an \(mbs(st.snap.chromeMB)) RAM, \(st.snap.chromeProcs) işlem" + (st.chromeTabs.map { ", \($0) sekme" } ?? "")
                         + ". Bellek Tasarrufu açıkken Chrome kullanmadığınız sekmeleri uyutur. Ayar sayfasında \"Maksimum\" seçerseniz en çok tasarruf edilir.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Chrome Performans Ayarlarını Aç") { ChromeInfo.openPerformanceSettings() }
                }
                TaskCard(icon: "arrow.down.circle", title: "macOS güncellemeleri", status: m.updateText, ok: m.updateText == "macOS güncel") {
                    HStack {
                        Button(m.checking ? "Kontrol ediliyor…" : "Şimdi Kontrol Et") { m.checkUpdates() }.disabled(m.checking)
                        Button("Yazılım Güncelleme'yi Aç") { Actions.openSoftwareUpdate() }
                    }
                }
                TaskCard(icon: "arrow.clockwise", title: "Yeniden başlatma", status: "\(Int(st.snap.uptimeDays)) gündür açık",
                         ok: st.snap.uptimeDays <= st.config.uptimeDaysMax) {
                    Text("Takas alanında \(gbs(st.snap.swapUsedGB)) var. Yeniden başlatmak belleği temizler ve bekleyen güncellemeleri uygular.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Yeniden Başlat…") { Actions.restart() }
                }
                if !m.message.isEmpty { Text(m.message).font(.callout.bold()) }
            }
            .padding(24)
        }
        .sheet(isPresented: $m.showMS) { MSPlanSheet() }
        .onAppear { m.reload() }
    }
}

struct MSPlanSheet: View {
    @ObservedObject var m = TasksModel.shared
    var body: some View {
        let plan = m.msPlan ?? MSPlan()
        VStack(alignment: .leading, spacing: 12) {
            Text("Microsoft 365'i Tamamen Kaldır").font(.title2.bold())
            if plan.isEmpty {
                Label("Microsoft 365'ten geriye bir şey kalmamış.", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            } else {
                Text("Aşağıdakiler Çöp Kutusu'na taşınacak. Sistem dosyaları için macOS yönetici şifrenizi isteyecek. İndirilenler ve Masaüstü'ndeki belgeleriniz etkilenmez.")
                    .font(.callout).foregroundStyle(.secondary)
                List {
                    if !plan.running.isEmpty {
                        Section("Kapatılacak uygulamalar") { ForEach(plan.running, id: \.self) { Text($0) } }
                    }
                    Section("Uygulamalar ve sistem dosyaları (\(plan.system.count))") {
                        ForEach(plan.system, id: \.self) { Text(tilde($0)).font(.caption.monospaced()) }
                    }
                    Section("Kullanıcı kalıntıları (\(plan.user.count))") {
                        ForEach(plan.user, id: \.self) { Text(tilde($0)).font(.caption.monospaced()) }
                    }
                    Section("Kurulum kayıtları (\(plan.receipts.count))") {
                        ForEach(plan.receipts, id: \.self) { Text($0).font(.caption.monospaced()) }
                    }
                }
                .frame(minHeight: 340)
            }
            if !m.msLog.isEmpty { Text(m.msLog).font(.callout.bold()) }
            HStack {
                Spacer()
                Button("Kapat") { m.showMS = false }
                if !plan.isEmpty && m.msLog.isEmpty {
                    Button(m.msRunning ? "Kaldırılıyor…" : "Kaldır") { m.runMS() }
                        .buttonStyle(.borderedProminent).tint(.red).disabled(m.msRunning)
                }
            }
        }
        .padding(20)
        .frame(width: 680)
    }
}
