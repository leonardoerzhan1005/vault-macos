import Foundation
import Testing
@testable import VaultAudit

@Suite struct SiteMonitorTests {
    let site = MonitoredSite(host: "shop.example.com", port: 443, tls: true, server: "web-1")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86_400

    func ok(expiresIn days: Double = 90) -> SiteCheck {
        SiteCheck(url: site.url, httpStatus: 200, certificateExpiry: now.addingTimeInterval(days * day + 3600))
    }

    @Test func downAlertNeedsTwoFailuresAndIsSentOnce() {
        var record = MonitorRecord()
        let fail = SiteCheck(url: site.url, error: "connection refused")
        #expect(SiteMonitor.update(&record, site: site, with: fail, now: now).isEmpty)
        let second = SiteMonitor.update(&record, site: site, with: fail, now: now)
        #expect(second.map(\.kind) == [.down])
        #expect(second[0].body.contains("connection refused"))
        #expect(second[0].severity == .danger)
        #expect(SiteMonitor.update(&record, site: site, with: fail, now: now).isEmpty)
        #expect(record.status(now: now) == .problem)
        #expect(SiteMonitor.update(&record, site: site, with: ok(), now: now).map(\.kind) == [.recovered])
        #expect(record.status(now: now) == .ok)
    }

    @Test func serverErrorsCountAsDownButClientErrorsDont() {
        #expect(SiteMonitor.isFailure(SiteCheck(url: "", httpStatus: 502)))
        #expect(!SiteMonitor.isFailure(SiteCheck(url: "", httpStatus: 403)))
        #expect(!SiteMonitor.isFailure(SiteCheck(url: "", httpStatus: 301)))
    }

    @Test func certificateRemindersOncePerThresholdAndAfterRenewal() {
        var record = MonitorRecord()
        #expect(SiteMonitor.update(&record, site: site, with: ok(expiresIn: 60), now: now).isEmpty)
        #expect(SiteMonitor.update(&record, site: site, with: ok(expiresIn: 20), now: now).map(\.kind) == [.certificateExpiring])
        #expect(SiteMonitor.update(&record, site: site, with: ok(expiresIn: 19), now: now).isEmpty)
        let six = SiteMonitor.update(&record, site: site, with: ok(expiresIn: 6), now: now)
        #expect(six.map(\.kind) == [.certificateExpiring])
        #expect(six[0].title.contains("6 days"))
        #expect(six[0].severity == .warning)
        let expired = SiteMonitor.update(&record, site: site, with: ok(expiresIn: -2), now: now)
        #expect(expired.map(\.kind) == [.certificateExpired])
        #expect(expired[0].severity == .danger)
        #expect(record.status(now: now) == .problem)
        // Renewed: quiet, and a later expiry warns again.
        #expect(SiteMonitor.update(&record, site: site, with: ok(expiresIn: 89), now: now).isEmpty)
        #expect(SiteMonitor.update(&record, site: site, with: ok(expiresIn: 10), now: now).map(\.kind) == [.certificateExpiring])
    }

    @Test func untrustedCertificateAlertsOnceAndNotForExpiredOnes() {
        var record = MonitorRecord()
        var bad = ok()
        bad.certificateError = "hostname mismatch"
        #expect(SiteMonitor.update(&record, site: site, with: bad, now: now).map(\.kind) == [.certificateUntrusted])
        #expect(SiteMonitor.update(&record, site: site, with: bad, now: now).isEmpty)
        #expect(SiteMonitor.update(&record, site: site, with: ok(), now: now).isEmpty)
        var expired = ok(expiresIn: -1)
        expired.certificateError = "expired"
        #expect(SiteMonitor.update(&record, site: site, with: expired, now: now).map(\.kind) == [.certificateExpired])
    }

    @Test func levels() {
        #expect(SiteMonitor.certificateLevel(daysLeft: 45) == 0)
        #expect(SiteMonitor.certificateLevel(daysLeft: 29) == 1)
        #expect(SiteMonitor.certificateLevel(daysLeft: 0) == 5)
        #expect(SiteMonitor.certificateLevel(daysLeft: -1) == 6)
    }
}
