import Foundation

/// Turns a report (and probes from the Mac) into green / yellow / red items with plain
/// explanations of what will or won't survive a reboot.
public enum AuditAnalyzer {
    public static let expiringSoonDays = 30
    public static let expiringNowDays = 7

    public static func overall(_ notes: [AuditNote]) -> AuditStatus {
        let known = notes.map(\.status).filter { $0 != .unknown }
        if let worst = known.max() { return worst }
        return notes.isEmpty ? .ok : .unknown
    }

    // MARK: Sites

    public static func site(_ site: WebSite, in report: AuditReport, check: SiteCheck?, now: Date = Date()) -> AuditItem {
        var notes: [AuditNote] = []
        let serverName = site.server.displayName
        if let own = report.configContainer(of: site) {
            notes += containerBootNotes(own, report: report, prefix: "\(serverName) (container “\(own.name)”)")
        } else if site.configFile?.hasPrefix("label:") == true || report.webServerUnit(site.server) == nil,
                  let proxy = report.proxyContainer(site.server) {
            notes += containerBootNotes(proxy, report: report, prefix: "\(serverName) (container “\(proxy.name)”)")
        } else if let unit = report.webServerUnit(site.server) {
            if !report.isRunning(unit) && !report.runningUnits.isEmpty {
                notes.append(AuditNote(.problem, "\(serverName) is not running (\(unit))."))
            }
            switch report.isEnabled(unit) {
            case .some(false): notes.append(AuditNote(.warning, "\(serverName) is not enabled at boot: after a reboot the site stays down. Fix: systemctl enable \(unit)"))
            case .some(true): notes.append(AuditNote(.ok, "\(serverName) starts at boot."))
            case .none: break
            }
        }
        for target in site.proxyTargets {
            notes += backendNotes(target, in: report)
        }
        if let check { notes += probeNotes(check, ssl: site.ssl, report: report, now: now) }
        let subtitle = [
            serverName,
            site.ports.map(String.init).joined(separator: ", "),
            site.proxyTargets.isEmpty ? site.root.map { "root \($0)" } : ("→ " + site.proxyTargets.joined(separator: ", ")) as String?,
        ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return AuditItem(id: site.id, title: site.primaryName ?? "(default server)", subtitle: subtitle,
                         status: overall(notes), notes: notes)
    }

    /// proxy_pass http://127.0.0.1:3000 → who listens on 3000, and will it come back?
    static func backendNotes(_ target: String, in report: AuditReport) -> [AuditNote] {
        // Traefik / caddy-docker-proxy labels: the container itself is the backend.
        if target.hasPrefix("container:") {
            let name = String(target.dropFirst("container:".count).split(separator: ":").first ?? "")
            guard let container = report.container(named: name) else {
                return [AuditNote(.unknown, "Backend container “\(name)” not found.")]
            }
            return containerBootNotes(container, report: report, prefix: "Backend is container “\(container.name)”")
        }
        // "http://app:3000" in a Docker setup: a container on the Docker network, not a host port.
        if let host = host(of: target), !isLocal(host) {
            if let container = report.container(named: host) {
                return containerBootNotes(container, report: report, prefix: "Backend “\(host)” is container “\(container.name)”")
            }
            if !host.allSatisfy({ $0.isNumber || $0 == "." }) {
                return [AuditNote(.unknown, "Backend \(target) (an upstream or another host; not checked).")]
            }
        }
        guard let port = port(of: target) else {
            return target.hasPrefix("unix:") ? [] : [AuditNote(.unknown, "Backend \(target) (an upstream; not checked).")]
        }
        if let container = report.container(publishing: port) {
            return containerBootNotes(container, report: report, prefix: "Backend on port \(port) is container “\(container.name)”")
        }
        guard let listener = report.listeners.first(where: { $0.port == port }) else {
            if report.listeners.isEmpty { return [AuditNote(.unknown, "Can’t see listening ports to check backend port \(port).")] }
            return [AuditNote(.problem, "Nothing listens on port \(port), so the site’s backend (\(target)) is down.")]
        }
        return processBootNotes(listener, report: report, role: "Backend on port \(port)")
    }

    /// "http://127.0.0.1:3000/x" → "127.0.0.1"; nil for unix sockets.
    static func host(of target: String) -> String? {
        if target.hasPrefix("unix:") { return nil }
        var rest = Substring(target)
        if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
        if let slash = rest.firstIndex(of: "/") { rest = rest[..<slash] }
        if rest.hasPrefix("[") { return rest.firstIndex(of: "]").map { String(rest[rest.index(after: rest.startIndex)..<$0]) } }
        if let colon = rest.lastIndex(of: ":") { rest = rest[..<colon] }
        return rest.isEmpty ? nil : String(rest)
    }

    static func isLocal(_ host: String) -> Bool {
        host == "localhost" || host.hasPrefix("127.") || host == "0.0.0.0" || host == "::1" || host == "::"
    }

    static func port(of target: String) -> Int? {
        var rest = Substring(target)
        if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
        if let slash = rest.firstIndex(of: "/") { rest = rest[..<slash] }
        guard let colon = rest.lastIndex(of: ":") else {
            return target.hasPrefix("http://") ? 80 : (target.hasPrefix("https://") ? 443 : nil)
        }
        return Int(rest[rest.index(after: colon)...])
    }

    static func processBootNotes(_ listener: Listener, report: AuditReport, role: String) -> [AuditNote] {
        let name = listener.process.map { "“\($0)”" } ?? "a process"
        guard let pid = listener.pid else {
            return [AuditNote(.unknown, "\(role): \(name) — Vault can’t see which program it is without root, so it can’t tell whether it starts at boot.")]
        }
        guard let process = report.processes[pid] else {
            return [AuditNote(.unknown, "\(role): \(name) (pid \(pid)).")]
        }
        if let unit = process.unit, !unit.hasSuffix(".scope") {
            if unit.hasPrefix("user@") {
                return [AuditNote(.warning, "\(role): \(name) runs as a user service (\(unit)); it starts at boot only with lingering enabled (loginctl enable-linger).")]
            }
            switch report.isEnabled(unit) {
            case .some(false): return [AuditNote(.warning, "\(role): \(name) runs in \(unit), which is not enabled at boot. Fix: systemctl enable \(unit)")]
            case .some(true): return [AuditNote(.ok, "\(role): \(name) runs in \(unit) and starts at boot.")]
            case .none: return [AuditNote(.ok, "\(role): \(name) runs in \(unit).")]
            }
        }
        let command = process.command
        if report.rebootCron.contains(where: { $0.contains(command) }) {
            return [AuditNote(.ok, "\(role): \(name) is started by an @reboot cron job.")]
        }
        return [AuditNote(.warning, "\(role): \(name) (pid \(pid)) was started by hand, outside systemd. After a reboot it won’t come back; make it a systemd service.")]
    }

    static func probeNotes(_ check: SiteCheck, ssl: Bool, report: AuditReport, now: Date) -> [AuditNote] {
        var notes: [AuditNote] = []
        if let error = check.error {
            notes.append(AuditNote(.problem, "\(check.url) doesn’t answer from this Mac: \(error)"))
        } else if let status = check.httpStatus {
            switch status {
            case 500...: notes.append(AuditNote(.problem, "\(check.url) answers with an error: HTTP \(status)."))
            case 400..<500: notes.append(AuditNote(.warning, "\(check.url) answers HTTP \(status)."))
            default: notes.append(AuditNote(.ok, "\(check.url) answers HTTP \(status)."))
            }
        }
        notes += dnsNotes(check, report: report)
        if ssl || check.url.hasPrefix("https") {
            notes += certificateNotes(check, report: report, now: now)
        }
        return notes
    }

    /// Does the domain point at this server?
    public static func dnsNotes(_ check: SiteCheck, report: AuditReport) -> [AuditNote] {
        guard !check.addresses.isEmpty else { return [] }
        let domain = check.url.components(separatedBy: "://").last?.split(separator: ":").first.map(String.init) ?? check.url
        let points = check.addresses.prefix(3).joined(separator: ", ")
        if report.addresses.isEmpty {
            return [AuditNote(.unknown, "\(domain) points to \(points); Vault couldn’t read this server’s addresses to compare.")]
        }
        if check.addresses.contains(where: { report.addresses.contains($0.lowercased()) }) {
            return [AuditNote(.ok, "\(domain) points to this server (\(points)).")]
        }
        let mine = report.addresses.sorted().prefix(3).joined(separator: ", ")
        if let server = check.serverHeader?.lowercased(), server.contains("cloudflare") {
            return [AuditNote(.unknown, "\(domain) goes through Cloudflare (\(points)), so its address can’t be compared with this server (\(mine)). Check in Cloudflare that it forwards to this server.")]
        }
        return [AuditNote(.warning, "\(domain) points to \(points), not to this server (\(mine)). Visitors reach another server or a proxy/CDN; the checks above are about that server, not this one.")]
    }

    public static func certificateNotes(_ check: SiteCheck, report: AuditReport, now: Date) -> [AuditNote] {
        var notes: [AuditNote] = []
        if let error = check.certificateError {
            notes.append(AuditNote(.problem, "Certificate is not trusted: \(error)"))
        }
        if let expiry = check.certificateExpiry {
            let days = daysLeft(until: expiry, now: now)
            let date = expiry.formatted(date: .abbreviated, time: .omitted)
            if days < 0 {
                notes.append(AuditNote(.problem, "Certificate EXPIRED on \(date) (\(-days) days ago). Renew it now."))
            } else if days < expiringNowDays {
                notes.append(AuditNote(.problem, "Certificate expires on \(date) — in \(days) days. Renew it now."))
            } else if days < expiringSoonDays {
                notes.append(AuditNote(.warning, "Certificate expires on \(date) — in \(days) days."))
            } else {
                notes.append(AuditNote(.ok, "Certificate valid until \(date) (\(days) days left)."))
            }
            let renewal = report.renewal
            if renewal.isEmpty {
                notes.append(AuditNote(days < expiringSoonDays ? .problem : .warning,
                                       "No automatic renewal found (certbot/acme.sh timer or cron): it has to be renewed by hand before \(date)."))
            } else {
                notes.append(AuditNote(.ok, "Renews automatically: \(renewal.joined(separator: "; "))."))
            }
        }
        return notes
    }

    public static func daysLeft(until date: Date, now: Date) -> Int {
        Int((date.timeIntervalSince(now) / 86_400).rounded(.down))
    }

    // MARK: Containers

    public static func container(_ container: Container, in report: AuditReport) -> AuditItem {
        var notes: [AuditNote] = []
        if !container.isRunning {
            notes.append(AuditNote(.problem, "Not running: \(container.statusText)."))
        } else {
            notes += containerBootNotes(container, report: report, prefix: "It")
        }
        let subtitle = [container.image, container.composeProject.map { "compose: \($0)" }, container.ports.isEmpty ? nil : container.ports]
            .compactMap { $0 }.joined(separator: " · ")
        return AuditItem(id: "container|\(container.name)", title: container.name, subtitle: subtitle,
                         status: overall(notes), notes: notes)
    }

    static func containerBootNotes(_ container: Container, report: AuditReport, prefix: String) -> [AuditNote] {
        var notes: [AuditNote] = []
        if !container.isRunning {
            notes.append(AuditNote(.problem, "\(prefix) is stopped (\(container.statusText))."))
            return notes
        }
        switch container.restartPolicy {
        case "always", "unless-stopped":
            notes.append(AuditNote(.ok, "\(prefix) restarts at boot (restart: \(container.restartPolicy ?? ""))."))
        case "on-failure":
            notes.append(AuditNote(.warning, "\(prefix) has restart: on-failure — it restarts after crashes but NOT after a reboot. Use unless-stopped."))
        case .some(let policy):
            notes.append(AuditNote(.warning, "\(prefix) won’t start after a reboot (restart: \(policy.isEmpty ? "no" : policy)). Set restart: unless-stopped."))
        case .none:
            notes.append(AuditNote(.unknown, "\(prefix): restart policy unknown."))
        }
        if report.isEnabled("docker.service") == false {
            notes.append(AuditNote(.warning, "Docker itself is not enabled at boot. Fix: systemctl enable docker"))
        }
        return notes
    }

    // MARK: Ports and boot

    public static func listener(_ listener: Listener, in report: AuditReport) -> AuditItem {
        var notes: [AuditNote] = []
        if let container = report.container(publishing: listener.port) {
            notes += containerBootNotes(container, report: report, prefix: "Container “\(container.name)”")
        } else {
            notes += processBootNotes(listener, report: report, role: "Port \(listener.port)")
        }
        let subtitle = [listener.process, listener.isLocalOnly ? "this server only" : "open to the network (\(listener.address))"]
            .compactMap { $0 }.joined(separator: " · ")
        return AuditItem(id: "port|\(listener.id)", title: "Port \(listener.port)", subtitle: subtitle,
                         status: overall(notes), notes: notes)
    }

    /// Server-wide things that decide what a reboot leaves running.
    public static func bootChecks(_ report: AuditReport) -> [AuditItem] {
        var items: [AuditItem] = []
        let firewall = report.persistentFirewall
        items.append(AuditItem(
            id: "boot|firewall", title: "Firewall",
            subtitle: firewall.isEmpty ? "nothing enabled at boot" : firewall.joined(separator: ", "),
            status: firewall.isEmpty ? .warning : .ok,
            notes: [firewall.isEmpty
                ? AuditNote(.warning, "No firewall service or saved rules start at boot. Rules added by hand (iptables/nft) are lost on reboot.")
                : AuditNote(.ok, "Firewall comes back at boot: \(firewall.joined(separator: ", ")).")]))
        let missing = report.mountsMissingFromFstab
        items.append(AuditItem(
            id: "boot|mounts", title: "Disks and shares",
            subtitle: missing.isEmpty ? "all in /etc/fstab" : "\(missing.count) not in /etc/fstab",
            status: missing.isEmpty ? .ok : .warning,
            notes: missing.isEmpty
                ? [AuditNote(.ok, "Every mounted disk or share is listed in /etc/fstab.")]
                : missing.map { AuditNote(.warning, "\($0.target) (\($0.source), \($0.type)) is mounted now but not in /etc/fstab: it won’t be mounted after a reboot.") }))
        let reboot = report.rebootCron
        if !reboot.isEmpty {
            items.append(AuditItem(id: "boot|cron", title: "@reboot jobs", subtitle: "\(reboot.count) in cron", status: .ok,
                                   notes: reboot.map { AuditNote(.ok, "Runs at boot: \($0)") }))
        }
        if report.containers.isEmpty == false || report.unitFiles["docker.service"] != nil {
            let enabled = report.isEnabled("docker.service")
            items.append(AuditItem(
                id: "boot|docker", title: "Docker", subtitle: enabled == true ? "starts at boot" : "not enabled at boot",
                status: enabled == false ? .warning : (enabled == nil ? .unknown : .ok),
                notes: [enabled == false
                    ? AuditNote(.warning, "docker.service is not enabled: no container starts after a reboot. Fix: systemctl enable docker")
                    : AuditNote(enabled == nil ? .unknown : .ok, enabled == nil ? "Docker’s boot setting is unknown." : "Docker starts at boot.")]))
        }
        if !report.isRoot {
            items.append(AuditItem(
                id: "boot|root", title: "Limited view", subtitle: "signed in without root", status: .unknown,
                notes: [AuditNote(.unknown, "Some processes and configs are only visible to root. Vault never uses sudo for the audit, so these show as “unknown”.")]))
        }
        return items
    }
}
