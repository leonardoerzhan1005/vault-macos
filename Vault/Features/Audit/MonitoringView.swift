import AppKit
import SwiftUI
import VaultAudit

/// Window → Monitoring: every monitored site of every server, grouped by server.
struct MonitoringView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(LockController.self) private var lock
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var collapsed: Set<String> = []

    var body: some View {
        Group {
            if lock.isLocked {
                ContentUnavailableView("Vault is locked", systemImage: "lock",
                                       description: Text("Unlock Vault to see the monitored sites. Checks and notifications keep running."))
            } else if env.monitor.sites.isEmpty && env.monitor.servers.isEmpty {
                ContentUnavailableView {
                    Label("No monitored sites yet", systemImage: "bell.badge")
                } description: {
                    Text("Open a server and run Server Audit: the sites it finds are watched here, with a notification when one goes down or its SSL certificate expires.")
                }
            } else {
                list
            }
        }
        .frame(minWidth: 520, minHeight: 360)
        .toolbar {
            ToolbarItemGroup {
                if env.monitor.isChecking { ProgressView().controlSize(.small) }
                Button { Task { await env.monitor.checkAll(); await env.monitor.checkServers() } } label: {
                    Label("Check Now", systemImage: "arrow.clockwise")
                }
                .disabled(env.monitor.isChecking || env.monitor.sites.isEmpty || lock.isLocked)
                Button { openSettings() } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Interval and notifications (Settings → Monitoring)")
            }
        }
        .navigationTitle("Monitoring")
        .navigationSubtitle(summary)
    }

    private var summary: String {
        let monitor = env.monitor
        let servers = Set(monitor.sites.map { $0.connectionID?.uuidString ?? $0.server }).union(monitor.servers.keys.map(\.uuidString))
        var parts = ["\(monitor.sites.count) sites on \(servers.count) servers"]
        if monitor.downCount > 0 { parts.append("\(monitor.downCount) down") }
        if monitor.certificateIssueCount > 0 { parts.append("\(monitor.certificateIssueCount) SSL to renew") }
        if let last = monitor.lastRun { parts.append("checked \(last.formatted(date: .omitted, time: .shortened))") }
        return parts.joined(separator: " · ")
    }

    private var list: some View {
        List {
            ForEach(env.monitor.groups) { group in
                Section(isExpanded: Binding(get: { !collapsed.contains(group.id) },
                                            set: { if $0 { collapsed.remove(group.id) } else { collapsed.insert(group.id) } })) {
                    if let id = group.connectionID, let server = env.monitor.servers[id] {
                        ServerCheckRow(server: server)
                    }
                    ForEach(group.sites) { site in
                        MonitoringRow(site: site, record: env.monitor.records[site.id])
                            .contextMenu {
                                if let url = URL(string: site.url) {
                                    Button("Open in Browser") { NSWorkspace.shared.open(url) }
                                }
                                Button("Copy Address") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(site.url, forType: .string)
                                }
                                Divider()
                                Button("Stop Monitoring") { env.monitor.remove(site.id) }
                            }
                    }
                } header: {
                    header(group)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func header(_ group: SiteMonitorService.ServerGroup) -> some View {
        HStack(spacing: 8) {
            StatusDot(status: group.status)
            Text(group.server).font(.headline)
            let counts = Dictionary(grouping: group.sites) { env.monitor.status(of: $0) }.mapValues(\.count)
            HStack(spacing: 6) {
                ForEach([AuditStatus.problem, .warning, .ok], id: \.self) { status in
                    if let count = counts[status] {
                        HStack(spacing: 2) {
                            StatusDot(status: status)
                            Text("\(count)").monospacedDigit()
                        }
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Spacer()
            if let id = group.connectionID, let load = env.monitor.loads[id] {
                LoadSummary(load: load)
            }
            if let id = group.connectionID {
                Button("Open Server") { openWindow(id: "session", value: SessionRequest(connectionID: id)) }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Connect, then run Server Audit again to refresh its sites")
            }
        }
    }
}

/// The hourly background check of one server: when, and what's wrong inside it.
private struct ServerCheckRow: View {
    let server: MonitoredServer

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                StatusDot(status: server.status)
                Image(systemName: "clock.badge.checkmark").foregroundStyle(.secondary)
                Text(headline).fontWeight(.medium)
                Spacer()
            }
            if let error = server.lastError {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            ForEach(server.problems.values.sorted(), id: \.self) { problem in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    StatusDot(status: .problem)
                    Text(problem).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 18)
            }
        }
        .padding(.vertical, 2)
    }

    private var headline: String {
        guard let checked = server.lastCheck else { return "Hourly server check: not run yet" }
        let when = checked.formatted(date: .omitted, time: .shortened)
        if server.lastError != nil { return "Hourly server check failed at \(when)" }
        return server.problems.isEmpty ? "Server OK (containers, web server, backends) · \(when)"
                                       : "\(server.problems.count) problem(s) inside the server · \(when)"
    }
}

/// "CPU 12% · RAM 63% · Disk 81%" from the last time the server's Load view was open.
private struct LoadSummary: View {
    let load: LoadSnapshot

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(status: load.auditStatus)
            Text(text).monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .help("Server load at \(load.date.formatted(date: .abbreviated, time: .shortened)). Open the server and click Load for live numbers.")
    }

    private var text: String {
        var parts: [String] = []
        if let cpu = load.cpu { parts.append("CPU \(LoadView.percent(cpu))") }
        parts.append("RAM \(LoadView.percent(load.memory))")
        if let disk = load.disk { parts.append("Disk \(LoadView.percent(disk))") }
        parts.append(load.date.formatted(.relative(presentation: .named)))
        return parts.joined(separator: " · ")
    }
}

private struct MonitoringRow: View {
    let site: MonitoredSite
    let record: MonitorRecord?

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(status: record?.status() ?? .unknown)
            VStack(alignment: .leading, spacing: 1) {
                Text(site.host).fontWeight(.medium).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer()
            if let expiry = record?.certificateExpiry {
                let badge = CertificateBadge(daysLeft: AuditAnalyzer.daysLeft(until: expiry, now: Date()), expiry: expiry)
                Text(badge.text)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(StatusDot.color(badge.status).opacity(0.18)))
                    .foregroundStyle(StatusDot.color(badge.status))
                    .help("Certificate valid until \(expiry.formatted(date: .long, time: .omitted))")
            }
        }
        .padding(.vertical, 2)
    }

    private var detail: String {
        guard let record, let checked = record.lastChecked else { return "\(site.url) · not checked yet" }
        var parts = [site.url]
        if record.isDown { parts.append("DOWN") }
        if let result = record.lastResult { parts.append(result) }
        if let error = record.certificateError { parts.append("certificate: \(error)") }
        parts.append(checked.formatted(date: .omitted, time: .shortened))
        return parts.joined(separator: " · ")
    }
}

/// Menu bar icon: turns red when a site is down or a certificate is about to break.
struct MonitoringMenu: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let monitor = env.monitor
        if monitor.sites.isEmpty {
            Text("No monitored sites")
        } else {
            Text("\(monitor.sites.count) sites · \(monitor.downCount) down · \(monitor.certificateIssueCount) SSL to renew")
            let problems = monitor.sites.filter { monitor.status(of: $0) >= .warning }
            if !problems.isEmpty {
                Divider()
                ForEach(problems.prefix(12)) { site in
                    Button(menuTitle(site)) {
                        if let url = URL(string: site.url) { NSWorkspace.shared.open(url) }
                    }
                }
            }
        }
        if !DangerAlertCenter.shared.active.isEmpty {
            Divider()
            Button("Acknowledge Danger Alerts") { DangerAlertCenter.shared.acknowledge() }
        }
        Divider()
        Button("Open Monitoring…") {
            openWindow(id: "monitoring")
            NSApp.activate()
        }
        Button("Check Now") { Task { await monitor.checkAll() } }
            .disabled(monitor.isChecking || monitor.sites.isEmpty)
    }

    private func menuTitle(_ site: MonitoredSite) -> String {
        let record = env.monitor.records[site.id]
        if record?.isDown == true { return "🔴 \(site.host) is down" }
        if let expiry = record?.certificateExpiry {
            let days = AuditAnalyzer.daysLeft(until: expiry, now: Date())
            return days < 0 ? "🔴 \(site.host): SSL expired" : "🟠 \(site.host): SSL \(days) d"
        }
        if record?.certificateError != nil { return "🔴 \(site.host): SSL not trusted" }
        return "🟠 \(site.host)"
    }
}

struct MonitoringMenuIcon: View {
    let status: AuditStatus
    var danger = false

    var body: some View {
        Image(systemName: danger ? "exclamationmark.octagon.fill" : (status >= .warning ? "bell.badge.fill" : "bell"))
    }
}
