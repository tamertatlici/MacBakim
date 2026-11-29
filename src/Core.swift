import Foundation
import AppKit
import UserNotifications
import Darwin

let APP_NAME = "MacBakım"
let APP_VERSION = "1.2.0"
let BUNDLE_ID = "com.tamertatlici.macbakim"

#if arch(x86_64)
let IS_INTEL = true
#else
let IS_INTEL = false
#endif

// MARK: - Yollar
enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static func h(_ rel: String) -> URL { home.appendingPathComponent(rel) }
    static func dir(_ u: URL) -> URL {
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var support: URL { dir(h("Library/Application Support/MacBakim")) }
    static var config: URL { support.appendingPathComponent("config.json") }
    static var state: URL { support.appendingPathComponent("state.json") }
    static var alertsLog: URL { support.appendingPathComponent("alerts.log") }
    static var actionsLog: URL { support.appendingPathComponent("actions.log") }
    static var reports: URL { dir(support.appendingPathComponent("reports")) }
    static var disabledAgents: URL { dir(support.appendingPathComponent("disabled-agents")) }
    static let systemDisabled = "/Library/Application Support/MacBakim-disabled"
    static var launchAgent: URL { h("Library/LaunchAgents/\(BUNDLE_ID).plist") }
}

/// Liste ayırıcı: Arapça'da "، ", diğer dillerde ", ".
var listSep: String { Lang.current == .ar ? "، " : ", " }
func tilde(_ p: String) -> String { p.replacingOccurrences(of: Paths.home.path, with: "~") }
func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
func gbs(_ v: Double) -> String { String(format: "%.1f GB", v) }
func mbs(_ mb: Double) -> String { mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb) }
func pct(_ v: Double) -> String {
    let n = String(Int(v.rounded()))
    switch Lang.current {
    case .tr: return "%" + n
    case .en: return n + "%"
    case .ar: return n + "٪"
    }
}
func bytesStr(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
func agoText(_ d: Date?) -> String {
    guard let d = d else { return t("Hiç açılmamış") }
    let days = Int(Date().timeIntervalSince(d) / 86400)
    if days < 1 { return t("Bugün") }
    if days < 30 { return t("{0} gün önce", days) }
    if days < 365 { return t("{0} ay önce", days / 30) }
    return t("{0} yıl önce", days / 365)
}
func sysctlInt(_ name: String) -> Int? {
    var v: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname(name, &v, &size, nil, 0) == 0 ? Int(v) : nil
}

// MARK: - Ayarlar (eşikler)
struct Config: Codable, Equatable {
    var intervalSec: Double = 20
    var cpuAppPct: Double = 90
    var cpuSustainMin: Double = 3
    var memFreePctMin: Double = 20
    var swapGBMax: Double = 4
    var chromeGBMax: Double = 4
    var chromeTabsMax: Double = 30
    var chromeTabCheck: Bool = true
    var diskFreePctMin: Double = 15
    var uptimeDaysMax: Double = 14
    var cooldownMin: Double = 60
    var notificationsOn: Bool = true
    var launchAtLogin: Bool = true
    var language: String = "tr"

    /// İlk kurulumda takas ve Chrome sınırları Mac'in RAM'ine göre ayarlanır (8 GB: 2 GB, 16 GB: 4 GB).
    init() {
        let ram = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        swapGBMax = max(2, (ram / 4).rounded())
        chromeGBMax = max(2, (ram / 4).rounded())
        let sys = (Locale.preferredLanguages.first ?? "tr").lowercased()
        language = sys.hasPrefix("tr") ? "tr" : (sys.hasPrefix("ar") ? "ar" : "en")
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d(_ k: CodingKeys, _ cur: Double) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil ?? cur }
        func b(_ k: CodingKeys, _ cur: Bool) -> Bool { (try? c.decodeIfPresent(Bool.self, forKey: k)) ?? nil ?? cur }
        intervalSec = d(.intervalSec, intervalSec)
        cpuAppPct = d(.cpuAppPct, cpuAppPct)
        cpuSustainMin = d(.cpuSustainMin, cpuSustainMin)
        memFreePctMin = d(.memFreePctMin, memFreePctMin)
        swapGBMax = d(.swapGBMax, swapGBMax)
        chromeGBMax = d(.chromeGBMax, chromeGBMax)
        chromeTabsMax = d(.chromeTabsMax, chromeTabsMax)
        chromeTabCheck = b(.chromeTabCheck, chromeTabCheck)
        diskFreePctMin = d(.diskFreePctMin, diskFreePctMin)
        uptimeDaysMax = d(.uptimeDaysMax, uptimeDaysMax)
        cooldownMin = d(.cooldownMin, cooldownMin)
        notificationsOn = b(.notificationsOn, notificationsOn)
        launchAtLogin = b(.launchAtLogin, launchAtLogin)
        language = ((try? c.decodeIfPresent(String.self, forKey: .language)) ?? nil) ?? language
    }
    static func load() -> Config {
        if let data = try? Data(contentsOf: Paths.config), let c = try? JSONDecoder().decode(Config.self, from: data) { return c }
        let c = Config(); c.save(); return c
    }
    func save() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? e.encode(self) { try? data.write(to: Paths.config, options: .atomic) }
    }
}

// MARK: - Kalıcı durum (her yazımda dosyadan yeniden okunur)
struct StateFile: Codable {
    var lastAlert: [String: Date]? = nil
    var knownAgents: [String]? = nil
    var lastUpdateCheck: Date? = nil
    var updateSummary: String? = nil
    var lastFullScan: Date? = nil
    var lastScore: Int? = nil
    var installedAt: Date? = nil
    var adobeDisabledAt: Date? = nil
    var microsoftRemovedAt: Date? = nil
    var lastAppUpdateCheck: Date? = nil
    var appUpdatesPending: [String]? = nil
}

enum Store {
    private static let lock = NSLock()
    static func read() -> StateFile {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: Paths.state), let s = try? dec.decode(StateFile.self, from: data) { return s }
        return StateFile()
    }
    static func update(_ f: (inout StateFile) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var s = read()
        f(&s)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(s) { try? data.write(to: Paths.state, options: .atomic) }
    }
}

// MARK: - Kabuk komutları
enum Shell {
    static let env: [String: String] = {
        var e = ProcessInfo.processInfo.environment
        e["LC_ALL"] = "en_US.UTF-8"
        e["LANG"] = "en_US.UTF-8"
        e["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/libexec"
        return e
    }()

    @discardableResult
    static func exec(_ path: String, _ args: [String]) -> (out: String, code: Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return ("\(error)", -1) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (String(decoding: data, as: UTF8.self), p.terminationStatus)
    }

    @discardableResult
    static func run(_ script: String) -> (out: String, code: Int32) {
        exec("/bin/zsh", ["-f", "-c", script])
    }

    /// zsh glob desenlerini genişletir; sadece gerçekten var olan yolları döner.
    static func glob(_ patterns: [String]) -> [String] {
        let r = run("setopt nullglob; for p in \(patterns.joined(separator: " ")); do [[ -e \"$p\" || -L \"$p\" ]] && print -r -- \"$p\"; done; true")
        var seen = Set<String>()
        return r.out.split(separator: "\n").map(String.init).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// macOS'un kendi yönetici şifresi penceresini açar. Şifreyi kullanıcı kendisi girer.
    static func runAsAdmin(_ script: String, prompt: String) -> (ok: Bool, out: String) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("macbakim-\(UUID().uuidString).sh")
        do { try script.write(to: tmp, atomically: true, encoding: .utf8) } catch { return (false, "\(error)") }
        defer { try? FileManager.default.removeItem(at: tmp) }
        let esc = { (s: String) -> String in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let src = "do shell script \"/bin/zsh -f \" & quoted form of \"\(esc(tmp.path))\" with prompt \"\(esc(prompt))\" with administrator privileges"
        guard let obj = NSAppleScript(source: src) else { return (false, t("AppleScript oluşturulamadı")) }
        var err: NSDictionary?
        let res = obj.executeAndReturnError(&err)
        if let err = err {
            let num = (err[NSAppleScript.errorNumber] as? Int) ?? 0
            if num == -128 { return (false, t("Yönetici onayı iptal edildi.")) }
            return (false, (err[NSAppleScript.errorMessage] as? String) ?? t("Bilinmeyen hata"))
        }
        return (true, res.stringValue ?? "")
    }
}

// MARK: - Kayıtlar
enum Log {
    static let df: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }()
    static func append(_ url: URL, _ line: String) {
        let s = "\(df.string(from: Date()))  \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(s.utf8)); try? h.close()
        } else {
            try? s.write(to: url, atomically: true, encoding: .utf8)
        }
        if let a = try? FileManager.default.attributesOfItem(atPath: url.path), let size = a[.size] as? Int, size > 1_000_000,
           let all = try? String(contentsOf: url, encoding: .utf8) {
            let kept = all.split(separator: "\n").suffix(1500).joined(separator: "\n") + "\n"
            try? kept.write(to: url, atomically: true, encoding: .utf8)
        }
    }
    static func alert(_ s: String) { append(Paths.alertsLog, s) }
    static func action(_ s: String) { append(Paths.actionsLog, s) }
    static func tail(_ url: URL, _ n: Int) -> [String] {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Array(s.split(separator: "\n").suffix(n).map(String.init).reversed())
    }
}

// MARK: - Bildirimler
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private(set) var authorized = false

    func setup() {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in self.authorized = ok }
    }

    func send(_ title: String, _ body: String) {
        if authorized {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        } else {
            Shell.exec("/usr/bin/osascript", ["-e", "on run argv", "-e", "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run", title, body])
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in (NSApp.delegate as? AppDelegate)?.showMainWindow(.alerts) }
        completionHandler()
    }
}
