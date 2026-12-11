import Foundation

/// CPU, memory, disks and the busiest processes, read from /proc and df. Read-only and
/// cheap (about one second, most of it the CPU sample), so it can run every few seconds.
public struct ServerStats: Sendable, Hashable {
    public struct Disk: Sendable, Hashable, Identifiable {
        public var mount: String
        public var device: String
        public var totalKB: Int64
        public var usedKB: Int64
        public var id: String { mount }
        public var fraction: Double { totalKB > 0 ? Double(usedKB) / Double(totalKB) : 0 }
    }

    public struct Process: Sendable, Hashable, Identifiable {
        public var pid: Int
        public var user: String
        public var cpu: Double
        public var memory: Double
        public var command: String
        public var id: Int { pid }
    }

    public var date = Date()
    public var cores = 1
    public var load1 = 0.0
    public var load5 = 0.0
    public var load15 = 0.0
    /// 0…1 over the one-second sample; nil if /proc/stat wasn't readable.
    public var cpu: Double?
    /// Share of CPU time waiting for the disk (0…1).
    public var ioWait: Double?
    public var memoryTotalKB: Int64 = 0
    public var memoryAvailableKB: Int64 = 0
    public var swapTotalKB: Int64 = 0
    public var swapFreeKB: Int64 = 0
    public var uptimeSeconds: Double?
    public var disks: [Disk] = []
    public var processes: [Process] = []

    public init() {}

    public var memoryUsedFraction: Double {
        memoryTotalKB > 0 ? Double(memoryTotalKB - memoryAvailableKB) / Double(memoryTotalKB) : 0
    }

    public var swapUsedFraction: Double {
        swapTotalKB > 0 ? Double(swapTotalKB - swapFreeKB) / Double(swapTotalKB) : 0
    }

    /// Load average per core: above 1 means processes wait for the CPU.
    public var loadPerCore: Double { load1 / Double(max(1, cores)) }

    public var fullestDisk: Disk? { disks.max { $0.fraction < $1.fraction } }

    // MARK: Status

    public var cpuStatus: AuditStatus { Self.status((cpu ?? 0), warn: 0.80, bad: 0.95) }
    public var loadStatus: AuditStatus { Self.status(loadPerCore, warn: 1.0, bad: 2.0) }
    public var memoryStatus: AuditStatus { Self.status(memoryUsedFraction, warn: 0.85, bad: 0.95) }
    public var swapStatus: AuditStatus { swapTotalKB == 0 ? .ok : Self.status(swapUsedFraction, warn: 0.5, bad: 0.85) }
    public static func diskStatus(_ disk: Disk) -> AuditStatus { status(disk.fraction, warn: 0.80, bad: 0.90) }

    public var overallStatus: AuditStatus {
        ([cpuStatus, loadStatus, memoryStatus, swapStatus] + disks.map(Self.diskStatus)).max() ?? .ok
    }

    static func status(_ value: Double, warn: Double, bad: Double) -> AuditStatus {
        value >= bad ? .problem : (value >= warn ? .warning : .ok)
    }

    // MARK: Script

    static let body = #"""
    T=""; command -v timeout >/dev/null 2>&1 && T="timeout 5"
    echo "@@load"; cat /proc/loadavg 2>/dev/null
    echo "@@cores"; nproc 2>/dev/null || grep -c ^processor /proc/cpuinfo
    echo "@@stat1"; head -n 1 /proc/stat 2>/dev/null
    sleep 1
    echo "@@stat2"; head -n 1 /proc/stat 2>/dev/null
    echo "@@mem"; grep -E '^(MemTotal|MemAvailable|MemFree|Buffers|Cached|SwapTotal|SwapFree):' /proc/meminfo 2>/dev/null
    echo "@@uptime"; cat /proc/uptime 2>/dev/null
    echo "@@df"; $T df -Pk -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | head -n 40
    echo "@@ps"; $T ps -eo pid=,user=,pcpu=,pmem=,comm= --sort=-pcpu 2>/dev/null | head -n 8
    """#

    /// Same transport as the audit: base64 into /bin/sh, stderr folded in, exit 0.
    public static var command: String {
        "echo \(Data(body.utf8).base64EncodedString()) | base64 -d | sh 2>&1; exit 0"
    }

    // MARK: Parsing

    public init(output: String, date: Date = Date()) {
        self.date = date
        var sections: [String: [Substring]] = [:]
        var current = ""
        for line in output.split(separator: "\n") {
            if line.hasPrefix("@@") { current = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces); continue }
            sections[current, default: []].append(line)
        }
        func words(_ line: Substring?) -> [Substring] { line?.split(whereSeparator: { $0 == " " || $0 == "\t" }) ?? [] }

        let load = words(sections["load"]?.first)
        if load.count >= 3 {
            load1 = Double(load[0]) ?? 0
            load5 = Double(load[1]) ?? 0
            load15 = Double(load[2]) ?? 0
        }
        cores = max(1, Int(sections["cores"]?.first?.trimmingCharacters(in: .whitespaces) ?? "") ?? 1)

        let first = words(sections["stat1"]?.first).dropFirst().compactMap { Double($0) }
        let second = words(sections["stat2"]?.first).dropFirst().compactMap { Double($0) }
        if first.count >= 4, second.count == first.count {
            // user nice system idle iowait irq softirq steal …
            let deltas = zip(second, first).map { $0 - $1 }
            let total = deltas.reduce(0, +)
            let idle = deltas[3] + (deltas.count > 4 ? deltas[4] : 0)
            if total > 0 {
                cpu = min(1, max(0, (total - idle) / total))
                ioWait = deltas.count > 4 ? deltas[4] / total : nil
            }
        }

        var memory: [String: Int64] = [:]
        for line in sections["mem"] ?? [] {
            let parts = words(line)
            if parts.count >= 2 { memory[String(parts[0].dropLast())] = Int64(parts[1]) }
        }
        memoryTotalKB = memory["MemTotal"] ?? 0
        // Old kernels have no MemAvailable: free + buffers + cache is close enough.
        memoryAvailableKB = memory["MemAvailable"] ?? ((memory["MemFree"] ?? 0) + (memory["Buffers"] ?? 0) + (memory["Cached"] ?? 0))
        swapTotalKB = memory["SwapTotal"] ?? 0
        swapFreeKB = memory["SwapFree"] ?? 0

        uptimeSeconds = words(sections["uptime"]?.first).first.flatMap { Double($0) }

        disks = (sections["df"] ?? []).dropFirst().compactMap { line in
            let parts = words(line)
            guard parts.count >= 6, let total = Int64(parts[1]), let used = Int64(parts[2]), total > 0 else { return nil }
            return Disk(mount: parts[5...].joined(separator: " "), device: String(parts[0]), totalKB: total, usedKB: used)
        }
        .filter { !$0.mount.hasPrefix("/snap") && !$0.mount.hasPrefix("/boot/efi") && !$0.mount.hasPrefix("/run") }

        processes = (sections["ps"] ?? []).compactMap { line in
            let parts = words(line)
            guard parts.count >= 5, let pid = Int(parts[0]) else { return nil }
            return Process(pid: pid, user: String(parts[1]), cpu: Double(parts[2]) ?? 0, memory: Double(parts[3]) ?? 0,
                           command: parts[4...].joined(separator: " "))
        }
    }
}
