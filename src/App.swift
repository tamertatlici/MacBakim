import SwiftUI
import AppKit
import Combine

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--cli") {
            CLI.run(Array(args[(i + 1)...]))
            exit(0)
        }
        // Tek kopya: zaten çalışıyorsa onun penceresini aç ve çık.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: BUNDLE_ID).filter { $0.processIdentifier != getpid() }
        if !others.isEmpty {
            DistributedNotificationCenter.default().postNotificationName(.init(BUNDLE_ID + ".show"), object: nil, userInfo: nil, deliverImmediately: true)
            exit(0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var statusItem: NSStatusItem!
    let popover = NSPopover()
    var window: NSWindow?
    var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Notifier.shared.setup()
        let st = AppState.shared
        st.start()
        Installer.ensureLaunchAgent(st.config.launchAtLogin)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = statusItem.button {
            b.image = NSImage(systemSymbolName: "leaf.fill", accessibilityDescription: "MacBakım")
            b.imagePosition = .imageLeading
            b.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            b.action = #selector(togglePopover(_:))
            b.target = self
        }
        let hc = NSHostingController(rootView: MenuView())
        hc.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hc
        popover.behavior = .transient

        st.$snap.combineLatest(st.$warnings)
            .receive(on: RunLoop.main)
            .sink { [weak self] s, w in self?.updateStatus(s, w) }
            .store(in: &bag)

        DistributedNotificationCenter.default().addObserver(forName: .init(BUNDLE_ID + ".show"), object: nil, queue: .main) { _ in
            Task { @MainActor in (NSApp.delegate as? AppDelegate)?.showMainWindow(.overview) }
        }

        if !CommandLine.arguments.contains("--background") {
            var pane = Pane.overview
            if let i = CommandLine.arguments.firstIndex(of: "--pane"), i + 1 < CommandLine.arguments.count,
               let p = Pane.allCases.first(where: { "\($0)" == CommandLine.arguments[i + 1] }) { pane = p }
            showMainWindow(pane)
        }
    }

    func updateStatus(_ s: Snapshot, _ w: [Warn]) {
        guard let b = statusItem?.button else { return }
        let warn = !w.isEmpty
        let img = NSImage(systemSymbolName: warn ? "exclamationmark.triangle.fill" : "leaf.fill", accessibilityDescription: "MacBakım")
        img?.isTemplate = !warn
        b.image = img
        b.contentTintColor = warn ? .systemOrange : nil
        b.title = " " + pct(s.cpu)
        b.toolTip = t("MacBakım: işlemci {0}, bellek {1}, takas {2}", pct(s.cpu), gbs(s.memUsedGB), gbs(s.swapUsedGB)) + (warn ? "\n" + t("{0} uyarı", w.count) : "")
    }

    @objc func togglePopover(_ sender: Any?) {
        guard let b = statusItem.button else { return }
        if popover.isShown { popover.performClose(sender) }
        else {
            popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func showMainWindow(_ pane: Pane) {
        popover.performClose(nil)
        AppState.shared.section = pane
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1020, height: 720),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = APP_NAME
            w.contentViewController = NSHostingController(rootView: MainView())
            w.setContentSize(NSSize(width: 1020, height: 720))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            w.setFrameAutosaveName("MacBakimMain")
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow(AppState.shared.section ?? .overview)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

// MARK: - Komut satırı (aylık denetim ve otomasyon için)
enum CLI {
    static func run(_ args: [String]) {
        Lang.current = Lang(rawValue: ProcessInfo.processInfo.environment["MACBAKIM_LANG"] ?? Config.load().language) ?? .tr
        let cmd = args.first ?? "help"
        switch cmd {
        case "report":
            let sm = Sampler(); _ = sm.cpu(); Thread.sleep(forTimeInterval: 1)
            let s = sm.snapshot(withApps: true)
            if args.contains("--updates") {
                let u = Updates.check()
                Store.update { $0.lastUpdateCheck = Date(); $0.updateSummary = u }
                _ = AppUpdates.scan()
            }
            let r = Health.build(s, Config.load())
            Health.save(r)
            print(r.text)
        case "status":
            let sm = Sampler(); _ = sm.cpu(); Thread.sleep(forTimeInterval: 1)
            let s = sm.snapshot(withApps: true)
            print("arch=\(IS_INTEL ? "x86_64" : "arm64") cpu=\(pct(s.cpu)) mem=\(gbs(s.memUsedGB))/\(gbs(s.memTotalGB)) free=\(s.memFreePct)% pressure=\(s.pressure) swap=\(gbs(s.swapUsedGB)) disk_free=\(gbs(s.diskFreeGB)) uptime_days=\(Int(s.uptimeDays)) chrome=\(mbs(s.chromeMB))")
        case "warnings":
            for w in Watchers.check() { print("- \(w.title): \(w.detail)") }
        case "app-updates":
            let list = AppUpdates.scan()
            for a in list where a.hasUpdate { print("GÜNCELLEME  \(a.name)  \(a.installed) -> \(a.latest ?? "?")  [\(a.source.rawValue)]") }
            for a in list where !a.hasUpdate { print("            \(a.name)  \(a.installed)  [\(a.source.rawValue)] \(a.note)") }
            print("Toplam \(list.count) uygulama, \(list.filter { $0.hasUpdate }.count) güncelleme bekliyor.")
        case "ms-plan":
            let p = Microsoft.plan()
            print("Çalışan: \(p.running)")
            print("Sistem (\(p.system.count)):"); p.system.forEach { print("  \(tilde($0))") }
            print("Kullanıcı (\(p.user.count)):"); p.user.forEach { print("  \(tilde($0))") }
            print("Kayıtlar (\(p.receipts.count)):"); p.receipts.forEach { print("  \($0)") }
        case "ms-remove-user":
            let p = Microsoft.plan()
            let r = Microsoft.removeUser(p)
            Log.action("Microsoft 365 kullanıcı kalıntıları kaldırıldı (CLI): \(r.done) öğe")
            print("Çöp Kutusu'na taşındı: \(r.done)")
            if !r.failed.isEmpty { print("Taşınamadı (\(r.failed.count)):"); r.failed.forEach { print("  \(tilde($0))") } }
            let left = Microsoft.plan()
            print("Kalan: sistem \(left.system.count), kullanıcı \(left.user.count), kayıt \(left.receipts.count)")
        case "adobe-status":
            print("Acrobat kurulu: \(Adobe.isInstalled), güncelleyici aktif: \(Adobe.isUpdaterActive)")
            Adobe.updaterPlists().forEach { print("  \($0)") }
        case "alerts":
            Log.tail(Paths.alertsLog, Int(args.dropFirst().first ?? "50") ?? 50).forEach { print($0) }
        case "make-icon":
            IconMaker.make(args.count > 1 ? args[1] : "AppIcon.iconset")
        case "chrome":
            print("Chrome çalışıyor: \(ChromeInfo.isRunning()), sekme: \(ChromeInfo.tabCount().map(String.init) ?? "?"), Bellek Tasarrufu: \(ChromeInfo.memorySaverOn().map { $0 ? "açık" : "kapalı" } ?? "okunamadı")")
        case "version":
            print(APP_VERSION)
        default:
            print("MacBakım \(APP_VERSION) (\(IS_INTEL ? "Intel" : "Apple Silicon"))\nKomutlar: report [--updates] | status | warnings | app-updates | ms-plan | ms-remove-user | adobe-status | chrome | alerts [n] | make-icon <klasör> | version")
        }
    }
}
