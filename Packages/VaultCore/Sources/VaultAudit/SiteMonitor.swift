import Foundation

/// A site the monitor checks from this Mac every few minutes. Only the address and the
/// server's display name are stored: no credentials are needed to probe a site.
public struct MonitoredSite: Codable, Sendable, Hashable, Identifiable {
    public var host: String
    public var port: Int
    public var tls: Bool
    /// Name of the connection the site was found on (display only).
    public var server: String
    public var connectionID: UUID?

    public init(host: String, port: Int, tls: Bool, server: String, connectionID: UUID? = nil) {
        self.host = host
        self.port = port
        self.tls = tls
        self.server = server
        self.connectionID = connectionID
    }

    public var url: String {
        let defaultPort = tls ? 443 : 80
        return "\(tls ? "https" : "http")://\(host)\(port == defaultPort ? "" : ":\(port)")"
    }

    public var id: String { url }
}

/// What the monitor remembers about one site between checks, so it alerts on a change
/// and not on every check.
public struct MonitorRecord: Codable, Sendable, Hashable {
    public var lastChecked: Date?
    /// Last probe result in words ("HTTP 200", "connection refused").
    public var lastResult: String?
    public var consecutiveFailures = 0
    /// A "site is down" alert went out and the site hasn't come back yet.
    public var alertedDown = false
    public var certificateExpiry: Date?
    /// Highest certificate alert level already sent (see `SiteMonitor.certificateLevel`).
    public var alertedCertificateLevel = 0
    public var certificateError: String?
    public var alertedUntrusted = false

    public init() {}

    public var isDown: Bool { consecutiveFailures >= SiteMonitor.downAfterFailures }

    public func status(now: Date = Date()) -> AuditStatus {
        guard lastChecked != nil else { return .unknown }
        if isDown || certificateError != nil { return .problem }
        if let days = certificateExpiry.map({ AuditAnalyzer.daysLeft(until: $0, now: now) }) {
            if days < AuditAnalyzer.expiringNowDays { return .problem }
            if days < AuditAnalyzer.expiringSoonDays { return .warning }
        }
        return consecutiveFailures > 0 ? .warning : .ok
    }
}

public struct MonitorAlert: Sendable, Hashable {
    public enum Kind: String, Sendable {
        case down, recovered, certificateExpired, certificateExpiring, certificateUntrusted
    }

    /// info: no sound; warning: normal sound; danger: siren and a red window.
    public enum Severity: Int, Sendable, Comparable, CaseIterable {
        case info, warning, danger
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    public var kind: Kind
    public var severity: Severity
    public var siteID: String
    public var title: String
    public var body: String

    public init(kind: Kind, severity: Severity? = nil, siteID: String, title: String, body: String) {
        self.kind = kind
        self.severity = severity ?? Self.defaultSeverity(kind)
        self.siteID = siteID
        self.title = title
        self.body = body
    }

    public static func defaultSeverity(_ kind: Kind) -> Severity {
        switch kind {
        case .down, .certificateExpired: .danger
        case .certificateUntrusted: .warning
        case .certificateExpiring: .warning
        case .recovered: .info
        }
    }
}

public enum SiteMonitor {
    /// One failed check can be a blip: call it down after this many in a row.
    public static let downAfterFailures = 2
    /// Certificate reminders: when fewer than this many days are left (each sent once).
    public static let certificateThresholds = [30, 14, 7, 3, 1]

    /// 0 = fine; 1…5 = under 30/14/7/3/1 days; 6 = expired.
    public static func certificateLevel(daysLeft: Int) -> Int {
        if daysLeft < 0 { return certificateThresholds.count + 1 }
        return certificateThresholds.filter { daysLeft < $0 }.count
    }

    /// An error or HTTP 5xx is a failure. 4xx still means the server answers
    /// (often a login page or a blocked "/").
    public static func isFailure(_ check: SiteCheck) -> Bool {
        if check.error != nil { return true }
        if let status = check.httpStatus { return status >= 500 }
        return true
    }

    /// Applies a probe result to the record and returns the alerts to show.
    public static func update(_ record: inout MonitorRecord, site: MonitoredSite, with check: SiteCheck,
                              now: Date = Date()) -> [MonitorAlert] {
        var alerts: [MonitorAlert] = []
        record.lastChecked = now
        if let error = check.error {
            record.lastResult = error
        } else if let status = check.httpStatus {
            record.lastResult = "HTTP \(status)"
        }

        // Up / down.
        if isFailure(check) {
            record.consecutiveFailures += 1
            if record.isDown && !record.alertedDown {
                record.alertedDown = true
                alerts.append(MonitorAlert(
                    kind: .down, siteID: site.id,
                    title: "\(site.host) is down",
                    body: "\(site.url) doesn’t work: \(record.lastResult ?? "no answer"). Server: \(site.server)."))
            }
        } else {
            if record.alertedDown {
                alerts.append(MonitorAlert(
                    kind: .recovered, siteID: site.id,
                    title: "\(site.host) is back up",
                    body: "\(site.url) answers again (\(record.lastResult ?? "OK"))."))
            }
            record.consecutiveFailures = 0
            record.alertedDown = false
        }

        // Certificate: only when the TLS handshake got far enough to show one.
        guard site.tls, let expiry = check.certificateExpiry else { return alerts }
        if let previous = record.certificateExpiry, expiry > previous {
            record.alertedCertificateLevel = 0   // renewed
        }
        record.certificateExpiry = expiry
        let days = AuditAnalyzer.daysLeft(until: expiry, now: now)
        let level = certificateLevel(daysLeft: days)
        let date = expiry.formatted(date: .abbreviated, time: .omitted)
        if level == 0 {
            record.alertedCertificateLevel = 0
        } else if level > record.alertedCertificateLevel {
            record.alertedCertificateLevel = level
            if days < 0 {
                alerts.append(MonitorAlert(
                    kind: .certificateExpired, siteID: site.id,
                    title: "SSL certificate of \(site.host) has expired",
                    body: "It expired on \(date). Browsers now show a security warning. Renew it (for example: certbot renew)."))
            } else {
                // 30/14 days: a heads-up; under 7: warning; 3 days or less: danger.
                let severity: MonitorAlert.Severity = days <= 3 ? .danger : (days < AuditAnalyzer.expiringNowDays ? .warning : .info)
                alerts.append(MonitorAlert(
                    kind: .certificateExpiring, severity: severity, siteID: site.id,
                    title: "SSL certificate of \(site.host) expires in \(days) \(days == 1 ? "day" : "days")",
                    body: "Valid until \(date). Renew it before then, or check that automatic renewal works."))
            }
        }

        // Untrusted (wrong name, self-signed, broken chain). Expiry has its own alert.
        let untrusted = days >= 0 ? check.certificateError : nil
        record.certificateError = untrusted
        if let untrusted, !record.alertedUntrusted {
            record.alertedUntrusted = true
            alerts.append(MonitorAlert(
                kind: .certificateUntrusted, siteID: site.id,
                title: "SSL certificate of \(site.host) is not trusted",
                body: untrusted))
        } else if untrusted == nil {
            record.alertedUntrusted = false
        }
        return alerts
    }
}
