import AppKit
import SwiftUI
import UserNotifications
import VaultAudit

/// Settings → Monitoring: which sites Vault watches, how often, and notifications.
struct MonitorSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @AppStorage(MonitorSettings.enabledKey) private var enabled = true
    @AppStorage(MonitorSettings.intervalMinutesKey) private var interval = MonitorSettings.defaultInterval
    @AppStorage(MonitorSettings.addFromAuditKey) private var addFromAudit = true
    @AppStorage(MonitorSettings.menuBarKey) private var menuBarIcon = true
    @Environment(\.openWindow) private var openWindow
    @State private var authorization: UNAuthorizationStatus?

    var body: some View {
        let monitor = env.monitor
        Form {
            Section {
                Toggle("Check sites and notify me", isOn: $enabled)
                Picker("Check every", selection: $interval) {
                    Text("minute").tag(1)
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("hour").tag(60)
                }
                .disabled(!enabled)
                Toggle("Watch sites found by Server Audit", isOn: $addFromAudit)
                Toggle("Show status in the menu bar", isOn: $menuBarIcon)
                LabeledContent("All servers at a glance") {
                    Button("Open Monitoring Window") { openWindow(id: "monitoring") }
                }
                LabeledContent("Notifies when") {
                    Text("A site doesn’t answer twice in a row or answers 5xx; it comes back; the SSL certificate expires in 30, 14, 7, 3 or 1 days, has expired, or isn’t trusted.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                notificationStatus
            } footer: {
                Text("Sites are checked from this Mac while Vault is running, also when it’s locked or has no windows open.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if monitor.sites.isEmpty {
                    Text("No sites yet. Run Server Audit on a connection and click the bell next to a site.")
                        .foregroundStyle(.secondary)
                }
                ForEach(monitor.sites) { site in
                    MonitorSiteRow(site: site, record: monitor.records[site.id]) {
                        monitor.remove(site.id)
                    }
                }
            } header: {
                HStack {
                    Text("Sites")
                    Spacer()
                    if monitor.isChecking { ProgressView().controlSize(.small) }
                    Button("Check Now") { Task { await monitor.checkAll() } }
                        .disabled(monitor.isChecking || monitor.sites.isEmpty || !enabled)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(minHeight: 420)
        .task { authorization = await monitor.authorizationStatus() }
        .onChange(of: enabled) { monitor.start() }
        .onChange(of: interval) { monitor.start() }
    }

    @ViewBuilder
    private var notificationStatus: some View {
        LabeledContent("Notifications") {
            HStack {
                switch authorization {
                case .denied:
                    Text("Turned off for Vault").foregroundStyle(.red)
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                case .notDetermined:
                    Button("Allow Notifications") {
                        Task {
                            await env.monitor.requestAuthorization()
                            authorization = await env.monitor.authorizationStatus()
                        }
                    }
                default:
                    Button("Send Test Notification") {
                        Task { await env.monitor.sendTestNotification() }
                    }
                }
            }
        }
    }
}

private struct MonitorSiteRow: View {
    let site: MonitoredSite
    let record: MonitorRecord?
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(status: record?.status() ?? .unknown)
            VStack(alignment: .leading, spacing: 1) {
                Text(site.url).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let expiry = record?.certificateExpiry {
                let badge = CertificateBadge(daysLeft: AuditAnalyzer.daysLeft(until: expiry, now: Date()), expiry: expiry)
                Text(badge.text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(StatusDot.color(badge.status))
                    .help("Certificate valid until \(expiry.formatted(date: .long, time: .omitted))")
            }
            Button(action: remove) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Stop monitoring \(site.host)")
        }
    }

    private var detail: String {
        var parts = [site.server]
        if let record, let checked = record.lastChecked {
            if record.isDown { parts.append("DOWN") }
            if let result = record.lastResult { parts.append(result) }
            if let error = record.certificateError { parts.append("certificate: \(error)") }
            parts.append("checked \(checked.formatted(date: .omitted, time: .shortened))")
        } else {
            parts.append("not checked yet")
        }
        return parts.joined(separator: " · ")
    }
}
