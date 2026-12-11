import SwiftUI
import VaultAudit

/// "Audit" in a session window: sites, containers, ports and what survives a reboot,
/// each with a green / yellow / red status and plain explanations.
struct AuditView: View {
    let model: SessionModel
    @Environment(AppEnvironment.self) private var env
    private var audit: ServerAuditModel { model.audit }

    var body: some View {
        VStack(spacing: 0) {
            header
            switch audit.phase {
            case .idle:
                placeholder
            case .failed(let message):
                ContentUnavailableView {
                    Label("The audit didn’t finish", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { model.runAudit() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .running, .done:
                if audit.report == nil {
                    ProgressView("Reading the server…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    results
                }
            }
        }
    }

    private var header: some View {
        ClassicBar(height: 30) {
            Image(systemName: "stethoscope")
            Text("Server Audit").font(.system(size: 12, weight: .semibold))
            if let system = audit.report?.system, !system.isEmpty {
                Text(system).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer()
            if case .running(let step) = audit.phase {
                ProgressView().controlSize(.small)
                Text(step).foregroundStyle(.secondary)
                Button("Stop") { audit.cancel() }
                    .buttonStyle(ClassicBarButtonStyle())
            } else if let finished = audit.finishedAt {
                Text("Checked at \(finished.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
            }
            ForEach([AuditStatus.problem, .warning, .ok], id: \.self) { status in
                if let count = audit.counts[status], count > 0 {
                    HStack(spacing: 3) {
                        StatusDot(status: status)
                        Text("\(count)").monospacedDigit()
                    }
                    .help(Self.title(status))
                }
            }
            Button {
                model.runAudit()
            } label: {
                Label("Check Again", systemImage: "arrow.clockwise")
            }
            .buttonStyle(ClassicBarButtonStyle())
            .disabled(audit.isRunning)
            BackgroundChecksButton(model: model)
        }
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "stethoscope").font(.system(size: 40)).foregroundStyle(.tertiary)
            Text("Check what runs on this server and what comes back after a reboot.")
                .multilineTextAlignment(.center)
            Button("Run Audit") { model.runAudit() }.controlSize(.large)
            Text("Read-only: a fixed script, no sudo, nothing is changed.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var results: some View {
        List {
            if let error = audit.report?.apacheError {
                Section {
                    Label("apachectl -S failed: \(error). Sites were read from the config files instead; log in as root for the full list.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
            section("Sites (\(audit.sites.count))", audit.sites, empty: "No nginx, Apache, Caddy or Traefik sites found.")
            if !audit.containers.isEmpty || audit.report?.dockerError != nil {
                Section("Containers") {
                    if let error = audit.report?.dockerError {
                        Label("Docker: \(error)", systemImage: "lock").foregroundStyle(.secondary)
                    }
                    ForEach(audit.containers) { AuditRow(item: $0, badge: nil) }
                }
            }
            section("After a reboot", audit.boot, empty: nil)
            section("Listening ports", audit.ports, empty: "No listening ports visible.")
            Section {
                Text("Vault ran a fixed read-only script (no sudo) and checked sites from this Mac. Status: green works and comes back after a reboot, yellow works now but won’t come back by itself, red is down or about to break.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.inset)
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [AuditItem], empty: String?) -> some View {
        Section(title) {
            if items.isEmpty, let empty {
                Text(empty).foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                AuditRow(item: item, badge: certificateBadge(for: item.id), monitor: monitorToggle(for: item.id))
            }
        }
    }

    /// Bell on a site row: notify me when this site goes down or its certificate expires.
    private func monitorToggle(for id: String) -> MonitorToggle? {
        guard let target = audit.targets[id], let site = model.monitoredSites([target]).first else { return nil }
        let monitor = env.monitor
        return MonitorToggle(isOn: monitor.isMonitored(site.id)) {
            if monitor.isMonitored(site.id) { monitor.remove(site.id) } else { monitor.add(site) }
        }
    }

    private func certificateBadge(for id: String) -> CertificateBadge? {
        guard let expiry = audit.checks[id]?.certificateExpiry else { return nil }
        return CertificateBadge(daysLeft: AuditAnalyzer.daysLeft(until: expiry, now: Date()), expiry: expiry)
    }

    static func title(_ status: AuditStatus) -> String {
        switch status {
        case .ok: "Works and comes back after a reboot"
        case .warning: "Works now, but won’t come back after a reboot (or needs attention soon)"
        case .problem: "Down or broken"
        case .unknown: "Can’t tell (needs root)"
        }
    }
}

struct MonitorToggle {
    let isOn: Bool
    let toggle: () -> Void
}

struct CertificateBadge {
    let daysLeft: Int
    let expiry: Date

    var status: AuditStatus {
        daysLeft < AuditAnalyzer.expiringNowDays ? .problem : (daysLeft < AuditAnalyzer.expiringSoonDays ? .warning : .ok)
    }

    var text: String { daysLeft < 0 ? "SSL expired" : "SSL \(daysLeft) d" }
}

struct StatusDot: View {
    let status: AuditStatus

    var body: some View {
        Circle()
            .fill(color)
            .overlay(Circle().stroke(Color.black.opacity(0.15), lineWidth: 0.5))
            .frame(width: 9, height: 9)
            .accessibilityLabel(AuditView.title(status))
    }

    var color: Color { Self.color(status) }

    static func color(_ status: AuditStatus) -> Color {
        switch status {
        case .ok: .green
        case .warning: .orange
        case .problem: .red
        case .unknown: .gray
        }
    }
}

/// One site / container / port: status, title, details; explanations unfold.
struct AuditRow: View {
    let item: AuditItem
    let badge: CertificateBadge?
    var monitor: MonitorToggle?
    @State private var isExpanded: Bool?

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { isExpanded ?? (item.status == .warning || item.status == .problem) },
                                            set: { isExpanded = $0 })) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(item.notes.enumerated()), id: \.offset) { _, note in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        StatusDot(status: note.status)
                        Text(note.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 2)
        } label: {
            HStack(spacing: 8) {
                StatusDot(status: item.status)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.body.weight(.semibold)).lineLimit(1)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer()
                if let badge {
                    Text(badge.text)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(StatusDot.color(badge.status).opacity(0.18)))
                        .foregroundStyle(StatusDot.color(badge.status))
                        .help("Certificate valid until \(badge.expiry.formatted(date: .long, time: .omitted))")
                }
                if let monitor {
                    Button(action: monitor.toggle) {
                        Image(systemName: monitor.isOn ? "bell.fill" : "bell.slash")
                            .foregroundStyle(monitor.isOn ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(monitor.isOn
                          ? "Monitored: Vault notifies you when this site goes down or its SSL certificate expires. Click to stop."
                          : "Not monitored. Click to get notified when this site goes down or its SSL certificate expires.")
                    .accessibilityLabel(monitor.isOn ? "Stop monitoring" : "Monitor this site")
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}
