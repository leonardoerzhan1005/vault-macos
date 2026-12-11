import AppKit
import Foundation
import Observation
import os
import UserNotifications
import VaultAudit
import VaultModels

enum MonitorSettings {
    static let enabledKey = "siteMonitorEnabled"
    static let intervalMinutesKey = "siteMonitorIntervalMinutes"
    static let addFromAuditKey = "siteMonitorAddFromAudit"
    static let menuBarKey = "siteMonitorMenuBarIcon"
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
    private(set) var isChecking = false
    private(set) var lastRun: Date?

    @ObservationIgnored private var scheduler: NSBackgroundActivityScheduler?
    @ObservationIgnored private let fileURL: URL
    private static let log = Logger(subsystem: Log.subsystem, category: "monitor")

    init(fileURL: URL = SiteMonitorService.defaultURL()) {
        self.fileURL = fileURL
        UserDefaults.standard.register(defaults: [
            MonitorSettings.enabledKey: true,
            MonitorSettings.intervalMinutesKey: MonitorSettings.defaultInterval,
            MonitorSettings.addFromAuditKey: true,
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
        return byServer.values.map { sites in
            let sorted = sites.sorted { a, b in
                let (sa, sb) = (status(of: a), status(of: b))
                return sa != sb ? sa > sb : a.host < b.host
            }
            let worst = sites.map { status(of: $0) }.filter { $0 != .unknown }.max() ?? .unknown
            return ServerGroup(server: sites[0].server, connectionID: sites[0].connectionID, sites: sorted, status: worst)
        }
        .sorted { $0.status != $1.status ? $0.status > $1.status : $0.server.localizedStandardCompare($1.server) == .orderedAscending }
    }

    /// Worst status of the sites found on one connection (nil when none are monitored).
    func status(ofConnection id: UUID) -> AuditStatus? {
        let mine = sites.filter { $0.connectionID == id }
        guard !mine.isEmpty else { return nil }
        return mine.map { status(of: $0) }.filter { $0 != .unknown }.max() ?? .unknown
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
        sites.map { status(of: $0) }.filter { $0 != .unknown }.max() ?? (sites.isEmpty ? .ok : .unknown)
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

    // MARK: Checking

    func checkAll() async {
        guard isEnabled else { return }
        await check(sites)
        lastRun = Date()
    }

    private func check(_ targets: [MonitoredSite]) async {
        guard !targets.isEmpty else { return }
        isChecking = true
        defer { isChecking = false }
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
        await post(MonitorAlert(kind: .down, siteID: "test",
                                title: "Vault site monitoring works",
                                body: "This is how Vault tells you that a site is down or its SSL certificate expires."))
    }

    private func post(_ alert: MonitorAlert) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = alert.kind == .recovered ? nil : .default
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
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        sites = stored.sites
        records = stored.records
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Stored(sites: sites, records: records))
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            Self.log.error("Saving monitored sites failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
