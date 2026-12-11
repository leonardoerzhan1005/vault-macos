import AppKit
import Foundation
import Observation
import os
import UserNotifications
import VaultAudit
import VaultModels
import VaultSecurity

enum MonitorSettings {
    static let enabledKey = "siteMonitorEnabled"
    static let intervalMinutesKey = "siteMonitorIntervalMinutes"
    static let addFromAuditKey = "siteMonitorAddFromAudit"
    static let menuBarKey = "siteMonitorMenuBarIcon"
    static let hourlyReportKey = "siteMonitorHourlyReport"
    static let loginItemConfiguredKey = "loginItemConfigured"
    static let defaultInterval = 5
}

/// Checks the monitored sites from this Mac every few minutes (also while Vault is locked
/// or has no windows open: no credentials are involved) and posts a notification when a
/// site goes down, comes back, or its SSL certificate expires or is about to.
@MainActor
@Observable
final class SiteMonitorService {
    private(set) var sites: [MonitoredSite] = []
    private(set) var records: [String: MonitorRecord] = [:]
    /// True while any site or server check runs.
    var isChecking: Bool { !sitesInFlight.isEmpty || !serversInFlight.isEmpty }
    private var sitesInFlight = InFlight<String>()
    var serversInFlight = InFlight<UUID>()
    /// Last load seen for each server (from an open "Load" view), by connection id.
    var loads: [UUID: LoadSnapshot] = [:]
    /// Servers checked every hour with the monitoring key.
    var servers: [UUID: MonitoredServer] = [:]
    @ObservationIgnored let keychain: (any KeychainService)?
    @ObservationIgnored let knownHosts: KnownHostsStore?
    private(set) var lastRun: Date?

    @ObservationIgnored private var scheduler: NSBackgroundActivityScheduler?
    @ObservationIgnored private var reportScheduler: NSBackgroundActivityScheduler?
    /// What was alerted, for the hourly report (kept for a day).
    private(set) var events: [Event] = []

    struct Event: Codable, Hashable {
        var date: Date
        var title: String
        var severity: Int
    }
    @ObservationIgnored private let fileURL: URL
    private static let log = Logger(subsystem: Log.subsystem, category: "monitor")

    init(fileURL: URL = SiteMonitorService.defaultURL(), keychain: (any KeychainService)? = nil, knownHosts: KnownHostsStore? = nil) {
        self.fileURL = fileURL
        self.keychain = keychain
        self.knownHosts = knownHosts
        UserDefaults.standard.register(defaults: [
            MonitorSettings.enabledKey: true,
            MonitorSettings.intervalMinutesKey: MonitorSettings.defaultInterval,
            MonitorSettings.addFromAuditKey: true,
            MonitorSettings.hourlyReportKey: true,
        ])
        load()
    }

    static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Vault", isDirectory: true).appendingPathComponent("site-monitor.json")
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: MonitorSettings.enabledKey) }

    var intervalMinutes: Int {
        max(1, UserDefaults.standard.integer(forKey: MonitorSettings.intervalMinutesKey))
    }

    func isMonitored(_ id: String) -> Bool { sites.contains { $0.id == id } }

    func status(of site: MonitoredSite) -> AuditStatus {
        records[site.id]?.status() ?? .unknown
    }

    /// Sites of one server, worst first.
    struct ServerGroup: Identifiable {
        let server: String
        let connectionID: UUID?
        let sites: [MonitoredSite]
        let status: AuditStatus
        var id: String { connectionID?.uuidString ?? server }
    }

    var groups: [ServerGroup] {
        let byServer = Dictionary(grouping: sites) { $0.connectionID?.uuidString ?? $0.server }
        var result = byServer.values.map { sites in
            let sorted = sites.sorted { a, b in
                let (sa, sb) = (status(of: a), status(of: b))
                return sa != sb ? sa > sb : a.host < b.host
            }
            var statuses = sites.map { status(of: $0) }
            if let id = sites[0].connectionID, let server = servers[id] { statuses.append(server.status) }
            let worst = statuses.filter { $0 != .unknown }.max() ?? .unknown
            return ServerGroup(server: sites[0].server, connectionID: sites[0].connectionID, sites: sorted, status: worst)
        }
        // Servers checked hourly that have no monitored sites yet.
        for server in servers.values where !sites.contains(where: { $0.connectionID == server.connectionID }) {
            result.append(ServerGroup(server: server.name, connectionID: server.connectionID, sites: [], status: server.status))
        }
        return result
        .sorted { $0.status != $1.status ? $0.status > $1.status : $0.server.localizedStandardCompare($1.server) == .orderedAscending }
    }

    /// Worst status of the sites found on one connection (nil when none are monitored).
    func status(ofConnection id: UUID) -> AuditStatus? {
        var statuses = sites.filter { $0.connectionID == id }.map { status(of: $0) }
        if let server = servers[id] { statuses.append(server.status) }
        guard !statuses.isEmpty else { return nil }
        return statuses.filter { $0 != .unknown }.max() ?? .unknown
    }

    var downCount: Int { sites.filter { records[$0.id]?.isDown == true }.count }

    /// Certificates expired, untrusted, or ending within 30 days.
    var certificateIssueCount: Int {
        sites.filter { site in
            guard let record = records[site.id] else { return false }
            if record.certificateError != nil { return true }
            guard let expiry = record.certificateExpiry else { return false }
            return AuditAnalyzer.daysLeft(until: expiry, now: Date()) < AuditAnalyzer.expiringSoonDays
        }.count
    }

    var overallStatus: AuditStatus {
        let statuses = sites.map { status(of: $0) } + servers.values.map(\.status)
        return statuses.filter { $0 != .unknown }.max() ?? (statuses.isEmpty ? .ok : .unknown)
    }

    // MARK: Schedule

    /// (Re)starts the periodic check with the current interval. Uses the system's
    /// background scheduler so checks keep running under App Nap.
    func start() {
        scheduler?.invalidate()
        scheduler = nil
        guard isEnabled else { return }
        let interval = TimeInterval(intervalMinutes * 60)
        let scheduler = NSBackgroundActivityScheduler(identifier: "dev.vault.site-monitor")
        scheduler.repeats = true
        scheduler.interval = interval
        scheduler.tolerance = min(60, interval / 5)
        scheduler.qualityOfService = .utility
        scheduler.schedule(Self.periodicBlock(for: self))
        self.scheduler = scheduler
        if !sites.isEmpty { Task { await checkAll() } }
        startHourlyReport()
        if !servers.isEmpty {
            Task {
                try? await Task.sleep(for: .seconds(20))
                await checkServers()
            }
        }
    }

    // MARK: Hourly report

    private func startHourlyReport() {
        reportScheduler?.invalidate()
        reportScheduler = nil
        guard UserDefaults.standard.bool(forKey: MonitorSettings.hourlyReportKey) else { return }
        let scheduler = NSBackgroundActivityScheduler(identifier: "dev.vault.hourly-report")
        scheduler.repeats = true
        scheduler.interval = 3600
        scheduler.tolerance = 300
        scheduler.qualityOfService = .utility
        scheduler.schedule(Self.reportBlock(for: self))
        reportScheduler = scheduler
    }

    private nonisolated static func reportBlock(
        for service: SiteMonitorService
    ) -> @Sendable (@escaping NSBackgroundActivityScheduler.CompletionHandler) -> Void {
        { [weak service] completion in
            guard let service else { return completion(.finished) }
            Task { @MainActor in
                await service.checkAll()
                await service.checkServers()
                await service.sendHourlyReport()
                completion(.finished)
            }
        }
    }

    /// Lines for the report: what happened in the last hour and what is still wrong.
    func hourlyReport(now: Date = Date()) -> (title: String, lines: [String])? {
        let recent = events.filter { now.timeIntervalSince($0.date) <= 3600 }.map(\.title)
        var still: [String] = []
        for site in sites {
            guard let record = records[site.id] else { continue }
            if record.isDown { still.append("\(site.host) is down (\(record.lastResult ?? "no answer"))") }
            if let expiry = record.certificateExpiry {
                let days = AuditAnalyzer.daysLeft(until: expiry, now: now)
                if days < 0 { still.append("\(site.host): SSL expired") } else if days < AuditAnalyzer.expiringNowDays { still.append("\(site.host): SSL ends in \(days) d") }
            }
            if record.certificateError != nil { still.append("\(site.host): SSL not trusted") }
        }
        for server in servers.values {
            if server.consecutiveFailures >= 2 { still.append("\(server.name): background check fails (\(server.lastError ?? "no answer"))") }
            still += server.problems.values.sorted().map { "\(server.name): \($0)" }
        }
        for load in loads.values where load.auditStatus == .problem && now.timeIntervalSince(load.date) < 7200 {
            still.append("\(load.server): high load (CPU \(Int((load.cpu ?? 0) * 100))%, RAM \(Int(load.memory * 100))%, disk \(Int((load.disk ?? 0) * 100))%)")
        }
        guard !recent.isEmpty || !still.isEmpty else { return nil }
        var lines: [String] = []
        if !recent.isEmpty { lines.append("Last hour: " + recent.prefix(5).joined(separator: "; ")) }
        if !still.isEmpty { lines.append("Still wrong: " + still.prefix(6).joined(separator: "; ")) }
        let title = still.isEmpty ? "Vault hourly report: \(recent.count) event(s)" : "Vault hourly report: \(still.count) problem(s)"
        return (title, lines)
    }

    func sendHourlyReport() async {
        guard let report = hourlyReport() else { return }
        await post(MonitorAlert(kind: .down, severity: .warning, siteID: "hourly-report",
                                title: report.title, body: report.lines.joined(separator: "\n")), log: false)
    }


    /// Built outside the main actor: the scheduler calls it on a background queue.
    private nonisolated static func periodicBlock(
        for service: SiteMonitorService
    ) -> @Sendable (@escaping NSBackgroundActivityScheduler.CompletionHandler) -> Void {
        { [weak service] completion in
            guard let service else { return completion(.finished) }
            Task { @MainActor in
                await service.checkAll()
                completion(.finished)
            }
        }
    }

    // MARK: Sites

    /// Sites found by an audit: added when "add automatically" is on (already monitored
    /// ones keep their history).
    func adopt(_ found: [MonitoredSite]) {
        guard UserDefaults.standard.bool(forKey: MonitorSettings.addFromAuditKey) else { return }
        let new = found.filter { !isMonitored($0.id) }
        guard !new.isEmpty else { return }
        sites += new
        save()
        Task { await requestAuthorization() }
        Task { await check(new) }
    }

    func add(_ site: MonitoredSite) {
        guard !isMonitored(site.id) else { return }
        sites.append(site)
        save()
        Task { await requestAuthorization() }
        Task { await check([site]) }
    }

    func remove(_ id: String) {
        sites.removeAll { $0.id == id }
        records[id] = nil
        save()
    }

    // MARK: Server load

    /// Called with every sample of an open "Load" view. Keeps the latest per server and
    /// notifies once when a disk gets nearly full or memory runs out.
    func record(_ stats: ServerStats, connectionID: UUID, server: String) {
        let previous = loads[connectionID]
        var snapshot = LoadSnapshot(stats: stats, server: server)
        snapshot.alertedDisk = previous?.alertedDisk ?? false
        snapshot.alertedMemory = previous?.alertedMemory ?? false
        var alerts: [MonitorAlert] = []
        if let disk = stats.fullestDisk, ServerStats.diskStatus(disk) == .problem {
            if !snapshot.alertedDisk {
                snapshot.alertedDisk = true
                alerts.append(MonitorAlert(kind: .down, severity: .danger, siteID: "load|\(connectionID)|disk",
                                           title: "Disk almost full on \(server)",
                                           body: "\(disk.mount) is \(Int(disk.fraction * 100))% full. Sites and databases fail when it reaches 100%."))
            }
        } else {
            snapshot.alertedDisk = false
        }
        if stats.memoryStatus == .problem && stats.swapStatus != .ok {
            if !snapshot.alertedMemory {
                snapshot.alertedMemory = true
                alerts.append(MonitorAlert(kind: .down, severity: .danger, siteID: "load|\(connectionID)|memory",
                                           title: "\(server) is running out of memory",
                                           body: "RAM \(Int(stats.memoryUsedFraction * 100))% used and swapping. Processes may be killed."))
            }
        } else {
            snapshot.alertedMemory = false
        }
        // Don't rewrite the file every 5 s: once a minute is plenty.
        let due = previous.map { snapshot.date.timeIntervalSince($0.savedAt ?? .distantPast) > 60 } ?? true
        snapshot.savedAt = due ? snapshot.date : previous?.savedAt
        loads[connectionID] = snapshot   // one change per sample for the views
        if due { save() }
        Task { for alert in alerts { await post(alert) } }
    }

    // MARK: Checking

    func checkAll() async {
        guard isEnabled else { return }
        await check(sites)
        lastRun = Date()
    }

    private func check(_ requested: [MonitoredSite]) async {
        // Skip sites another run is checking right now (it would count a failure twice).
        let ids = sitesInFlight.claim(requested.map(\.id))
        let targets = requested.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        defer { sitesInFlight.release(ids) }
        var alerts: [MonitorAlert] = []
        // At most 8 connections at a time.
        await withTaskGroup(of: (MonitoredSite, SiteCheck).self) { group in
            var next = targets.makeIterator()
            func addNext() {
                guard let site = next.next() else { return }
                group.addTask { (site, await SiteProbe.check(host: site.host, port: site.port, tls: site.tls)) }
            }
            for _ in 0..<8 { addNext() }
            for await (site, result) in group {
                // Removed while the check ran.
                if isMonitored(site.id) {
                    var record = records[site.id] ?? MonitorRecord()
                    alerts += SiteMonitor.update(&record, site: site, with: result)
                    records[site.id] = record
                }
                addNext()
            }
        }
        save()
        for alert in alerts { await post(alert) }
    }

    // MARK: Notifications

    func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func sendTestNotification() async {
        await post(MonitorAlert(kind: .down, severity: .warning, siteID: "test",
                                title: "Vault site monitoring works",
                                body: "This is how Vault tells you that a site is down or its SSL certificate expires."))
    }

    /// Danger alert with siren and red window, as the real thing would look.
    func sendTestDanger() async {
        await post(MonitorAlert(kind: .down, severity: .danger, siteID: "test-danger",
                                title: "TEST: example.com is down",
                                body: "This is a test of Vault’s danger alert. Press Acknowledge to silence it."))
    }

    func post(_ alert: MonitorAlert, log: Bool = true) async {
        if log {
            events.append(Event(date: Date(), title: alert.title, severity: alert.severity.rawValue))
            events.removeAll { Date().timeIntervalSince($0.date) > 86_400 }
        }
        if alert.severity == .danger {
            DangerAlertCenter.shared.raise(title: alert.title, body: alert.body)
        }
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = alert.severity == .danger ? "⚠️ \(alert.title)" : alert.title
        content.body = alert.body
        content.userInfo = ["severity": alert.severity.rawValue]
        switch alert.severity {
        case .info:
            content.sound = nil
            content.interruptionLevel = .passive
        case .warning:
            content.sound = .default
            content.interruptionLevel = .active
        case .danger:
            let siren = UserDefaults.standard.object(forKey: AlertSettings.sirenKey) as? Bool ?? true
            content.sound = siren && !DangerAlertCenter.shared.isSnoozed
                ? UNNotificationSound(named: UNNotificationSoundName(rawValue: AlertSettings.sirenFileName)) : .default
            // Breaks through Focus once the time-sensitive capability is enabled for Vault.
            content.interruptionLevel = .timeSensitive
        }
        content.threadIdentifier = alert.siteID
        // One per site and kind: a newer one replaces the older.
        let request = UNNotificationRequest(identifier: "monitor|\(alert.siteID)|\(alert.kind.rawValue)",
                                            content: content, trigger: nil)
        do {
            try await center.add(request)
        } catch {
            Self.log.error("Notification failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Storage (addresses only, no secrets)

    private struct Stored: Codable {
        var sites: [MonitoredSite]
        var records: [String: MonitorRecord]
        var loads: [UUID: LoadSnapshot]?
        var servers: [UUID: MonitoredServer]?
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        sites = stored.sites
        records = stored.records
        loads = stored.loads ?? [:]
        servers = stored.servers ?? [:]
    }

    func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Stored(sites: sites, records: records, loads: loads, servers: servers))
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            Self.log.error("Saving monitored sites failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// The last load numbers of a server, kept for the Monitoring window.
struct LoadSnapshot: Codable, Hashable {
    var date: Date
    var server: String
    var cpu: Double?
    var loadPerCore: Double
    var load1: Double
    var cores: Int
    var memory: Double
    var disk: Double?
    var diskMount: String?
    var status: Int
    var alertedDisk = false
    var alertedMemory = false
    var savedAt: Date?

    init(stats: ServerStats, server: String) {
        date = stats.date
        self.server = server
        cpu = stats.cpu
        loadPerCore = stats.loadPerCore
        load1 = stats.load1
        cores = stats.cores
        memory = stats.memoryUsedFraction
        disk = stats.fullestDisk?.fraction
        diskMount = stats.fullestDisk?.mount
        status = stats.overallStatus.rawValue
    }

    var auditStatus: AuditStatus { AuditStatus(rawValue: status) ?? .unknown }
}
