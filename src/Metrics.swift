import Foundation
import Darwin
import IOKit.ps
import AppKit

struct AppUsage: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let cpu: Double
    let memMB: Double
    let procs: Int
}

struct Snapshot {
    var cpu: Double = 0
    var memUsedGB: Double = 0
    var memTotalGB: Double = 16
    var memFreePct: Int = 100
    var pressure: Int = 1            // 1 normal, 2 uyarı, 4 kritik
    var swapUsedGB: Double = 0
    var swapTotalGB: Double = 0
    var diskFreeGB: Double = 0
    var diskTotalGB: Double = 0
    var uptimeDays: Double = 0
    var batteryPct: Int? = nil
    var charging: Bool = false
    var thermal: ProcessInfo.ThermalState = .nominal
    var apps: [AppUsage] = []

    var chromeApps: [AppUsage] { apps.filter { $0.name.hasPrefix("Google Chrome") } }
    var chromeMB: Double { chromeApps.reduce(0) { $0 + $1.memMB } }
    var chromeProcs: Int { chromeApps.reduce(0) { $0 + $1.procs } }
    var diskFreePct: Double { diskTotalGB > 0 ? diskFreeGB / diskTotalGB * 100 : 100 }
    var memPct: Double { memTotalGB > 0 ? memUsedGB / memTotalGB * 100 : 0 }
    var pressureText: String { pressure >= 4 ? t("Kritik") : (pressure >= 2 ? t("Yüksek") : t("Normal")) }
}

final class Sampler {
    private var prev: (u: UInt32, s: UInt32, i: UInt32, n: UInt32)?

    func cpu() -> Double {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let cap = Int(count)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: cap) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let cur = (u: info.cpu_ticks.0, s: info.cpu_ticks.1, i: info.cpu_ticks.2, n: info.cpu_ticks.3)
        defer { prev = cur }
        guard let p = prev else { return 0 }
        let du = Double(cur.u &- p.u), ds = Double(cur.s &- p.s), di = Double(cur.i &- p.i), dn = Double(cur.n &- p.n)
        let total = du + ds + di + dn
        return total > 0 ? min(100, (du + ds + dn) / total * 100) : 0
    }

    func memory() -> (used: Double, total: Double) {
        let total = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let cap = Int(count)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: cap) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return (0, total) }
        // Sayfa boyutu Apple Silicon'da 16 KB, Intel'de 4 KB; sistemden okunur.
        let page = Double(sysconf(_SC_PAGESIZE))
        let appPages = max(0, Double(Int64(stats.internal_page_count) - Int64(stats.purgeable_count)))
        let used = (appPages + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page / 1_073_741_824
        return (used, total)
    }

    func swap() -> (used: Double, total: Double) {
        var x = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &x, &size, nil, 0) == 0 else { return (0, 0) }
        return (Double(x.xsu_used) / 1_073_741_824, Double(x.xsu_total) / 1_073_741_824)
    }

    func disk() -> (free: Double, total: Double) {
        let url = URL(fileURLWithPath: "/")
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        let free = Double(v?.volumeAvailableCapacityForImportantUsage ?? 0) / 1e9
        let total = Double(v?.volumeTotalCapacity ?? 0) / 1e9
        return (free, total)
    }

    func uptimeDays() -> Double {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return 0 }
        return (Date().timeIntervalSince1970 - Double(tv.tv_sec)) / 86400
    }

    func battery() -> (pct: Int, charging: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        guard let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for src in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, src)?.takeUnretainedValue() as? [String: Any] else { continue }
            if let cur = desc[kIOPSCurrentCapacityKey] as? Int, let mx = desc[kIOPSMaxCapacityKey] as? Int, mx > 0 {
                return (cur * 100 / mx, (desc[kIOPSIsChargingKey] as? Bool) ?? false)
            }
        }
        return nil
    }

    static func appName(_ path: String) -> String {
        if let r = path.range(of: ".app/") {
            let prefix = path[..<r.lowerBound]
            if let slash = prefix.lastIndex(of: "/") { return String(prefix[prefix.index(after: slash)...]) }
            return String(prefix)
        }
        let last = (path as NSString).lastPathComponent
        return last.hasSuffix(".app") ? (last as NSString).deletingPathExtension : last
    }

    func apps() -> [AppUsage] {
        let out = Shell.exec("/bin/ps", ["-Ao", "pcpu=,rss=,comm="]).out
        var agg: [String: (cpu: Double, mem: Double, n: Int)] = [:]
        for raw in out.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3,
                  let cpu = Double(parts[0].replacingOccurrences(of: ",", with: ".")),
                  let rss = Double(parts[1]) else { continue }
            let name = Sampler.appName(String(parts[2]))
            let a = agg[name] ?? (0, 0, 0)
            agg[name] = (a.cpu + cpu, a.mem + rss / 1024, a.n + 1)
        }
        return agg.map { AppUsage(name: $0.key, cpu: $0.value.cpu, memMB: $0.value.mem, procs: $0.value.n) }
    }

    func snapshot(withApps: Bool) -> Snapshot {
        var s = Snapshot()
        s.cpu = cpu()
        let m = memory(); s.memUsedGB = m.used; s.memTotalGB = m.total
        s.memFreePct = sysctlInt("kern.memorystatus_level") ?? 100
        s.pressure = sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        let sw = swap(); s.swapUsedGB = sw.used; s.swapTotalGB = sw.total
        let d = disk(); s.diskFreeGB = d.free; s.diskTotalGB = d.total
        s.uptimeDays = uptimeDays()
        if let b = battery() { s.batteryPct = b.pct; s.charging = b.charging }
        s.thermal = ProcessInfo.processInfo.thermalState
        if withApps { s.apps = apps() }
        return s
    }
}

enum SystemInfo {
    static let summary: String = {
        let out = Shell.exec("/usr/sbin/system_profiler", ["SPHardwareDataType"]).out
        func v(_ k: String) -> String {
            for l in out.split(separator: "\n") {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix(k + ":") { return String(t.dropFirst(k.count + 1)).trimmingCharacters(in: .whitespaces) }
            }
            return ""
        }
        // Apple Silicon "Chip", Intel Mac'ler "Processor Name" satırını kullanır.
        let chip = v("Chip").isEmpty ? v("Processor Name") : v("Chip")
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v("Model Name")) (\(chip), \(v("Memory"))), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }()
}

enum ChromeInfo {
    static let bundle = "com.google.Chrome"
    static func isRunning() -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty }

    static func tabCount() -> Int? {
        guard isRunning() else { return nil }
        let r = Shell.exec("/usr/bin/osascript", ["-e", "tell application id \"com.google.Chrome\"", "-e", "set n to 0",
                                                  "-e", "repeat with w in windows", "-e", "set n to n + (count of tabs of w)",
                                                  "-e", "end repeat", "-e", "return n", "-e", "end tell"])
        return r.code == 0 ? Int(r.out.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
    }

    /// Chrome "Bellek Tasarrufu" durumu (Local State dosyasından, salt okunur).
    static func memorySaverOn() -> Bool? {
        let u = Paths.h("Library/Application Support/Google/Chrome/Local State")
        guard let d = try? Data(contentsOf: u),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let pt = j["performance_tuning"] as? [String: Any],
              let hem = pt["high_efficiency_mode"] as? [String: Any],
              let st = hem["state"] as? Int else { return nil }
        return st != 0
    }

    static func openPerformanceSettings() { openPage("chrome://settings/performance") }

    /// Chrome'da yeni sekmede bir sayfa açar (chrome:// sayfaları dahil).
    static func openPage(_ url: String) {
        Shell.exec("/usr/bin/osascript", ["-e", "on run argv", "-e", "tell application id \"com.google.Chrome\"", "-e", "activate",
                                          "-e", "if (count of windows) = 0 then make new window",
                                          "-e", "make new tab at end of tabs of front window with properties {URL:(item 1 of argv)}",
                                          "-e", "end tell", "-e", "end run", url])
    }
}
