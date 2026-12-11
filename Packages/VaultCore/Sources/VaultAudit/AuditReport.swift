import Foundation

/// Green / yellow / red. `unknown` when Vault can't tell (usually: needs root).
public enum AuditStatus: Int, Sendable, Comparable, CaseIterable {
    case ok, unknown, warning, problem
    public static func < (a: AuditStatus, b: AuditStatus) -> Bool { a.rawValue < b.rawValue }
}

public struct AuditNote: Sendable, Hashable {
    public var status: AuditStatus
    public var text: String
    public init(_ status: AuditStatus, _ text: String) {
        self.status = status
        self.text = text
    }
}

/// Result of probing a domain from this Mac.
public struct SiteCheck: Sendable, Hashable {
    public var url: String
    public var httpStatus: Int?
    public var error: String?
    public var certificateExpiry: Date?
    public var certificateIssuer: String?
    public var certificateError: String?
    /// Where the domain points (as resolved on this Mac).
    public var addresses: [String] = []
    /// The HTTP "Server:" header ("cloudflare", "nginx").
    public var serverHeader: String?
    public init(url: String, httpStatus: Int? = nil, error: String? = nil, certificateExpiry: Date? = nil,
                certificateIssuer: String? = nil, certificateError: String? = nil) {
        self.url = url
        self.httpStatus = httpStatus
        self.error = error
        self.certificateExpiry = certificateExpiry
        self.certificateIssuer = certificateIssuer
        self.certificateError = certificateError
    }
}

public struct AuditItem: Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var status: AuditStatus
    public var notes: [AuditNote]
}

/// Everything the audit found, parsed. Build with `AuditReport(output:)`.
public struct AuditReport: Sendable {
    public var system: String
    public var isRoot: Bool
    /// The server's own IPs (from the server, plus what the SSH host resolves to on the Mac).
    public var addresses: Set<String>
    public var sites: [WebSite]
    public var containers: [Container]
    public var dockerError: String?
    /// Why `apachectl -S` failed (sites then come from the config files only).
    public var apacheError: String?
    public var listeners: [Listener]
    public var processes: [Int: ProcessEntry]
    public var unitFiles: [String: String]
    public var runningUnits: Set<String>
    public var timers: [String]
    public var cron: [String]
    public var fstab: Set<String>
    public var mounts: [Mount]
    public var firewallText: String
    public var certificateTools: [String]
    public var date = Date()

    public init(output: String) {
        let s = AuditScript.sections(output)
        func text(_ section: AuditScript.Section) -> String { s[section] ?? "" }
        system = text(.system).split(separator: "\n").map { line -> String in
            line.hasPrefix("PRETTY_NAME=") ? String(line.dropFirst(12)).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) : String(line)
        }.filter { !$0.isEmpty }.joined(separator: " · ")
        isRoot = text(.user).trimmingCharacters(in: .whitespacesAndNewlines) == "0"
        let fromLabels = AuditParsers.labelSites(text(.proxyLabels))
        let labelledNames = Set(fromLabels.flatMap(\.names))
        // nginx-proxy's generated config repeats its VIRTUAL_HOST sites: keep the label version.
        var sites = AuditParsers.nginxSites(text(.nginx)).filter { site in
            !(site.configFile?.hasPrefix("docker:") == true && site.names.contains(where: labelledNames.contains))
        }
        sites += AuditParsers.mergeApache(files: AuditParsers.apacheFileSites(text(.apacheFiles)),
                                          running: AuditParsers.apacheSites(text(.apache)))
        apacheError = AuditParsers.apacheError(text(.apache))
        sites += AuditParsers.caddySites(text(.caddy))
        sites += fromLabels
        let labelled = Set(sites.flatMap(\.names))
        sites += AuditParsers.traefikFileSites(text(.traefikFiles)).filter { !$0.names.contains(where: labelled.contains) }
        addresses = AuditParsers.addresses(text(.addresses))
        self.sites = sites
        let docker = AuditParsers.containers(text(.docker), restart: text(.dockerRestart))
        containers = docker.containers
        dockerError = docker.error
        listeners = AuditParsers.listeners(text(.listeners)).sorted { $0.port < $1.port }
        processes = AuditParsers.processes(text(.processes))
        unitFiles = AuditParsers.unitFiles(text(.unitsEnabled))
        runningUnits = AuditParsers.runningUnits(text(.unitsRunning))
        timers = AuditParsers.timerUnits(text(.timers))
        cron = AuditParsers.cronLines(text(.cron))
        fstab = AuditParsers.fstabTargets(text(.fstab))
        mounts = AuditParsers.mounts(text(.mounts))
        firewallText = text(.firewall)
        certificateTools = text(.certificates).split(separator: "\n").map(String.init)
    }

    // MARK: Questions

    public func isEnabled(_ unit: String) -> Bool? {
        guard let state = unitFiles[unit] else { return nil }
        return ["enabled", "enabled-runtime", "static", "alias", "indirect", "generated"].contains(state)
    }

    public func isRunning(_ unit: String) -> Bool { runningUnits.contains(unit) }

    /// systemd unit of the web server (apache is apache2 on Debian, httpd on Red Hat).
    public func webServerUnit(_ server: WebSite.Server) -> String? {
        let candidates = switch server {
        case .nginx: ["nginx.service", "openresty.service"]
        case .apache: ["apache2.service", "httpd.service"]
        case .caddy: ["caddy.service"]
        case .traefik: ["traefik.service"]
        }
        return candidates.first { unitFiles[$0] != nil || runningUnits.contains($0) }
    }

    /// How certificates renew by themselves, if they do.
    public var renewal: [String] {
        var found: [String] = []
        for timer in Set(timers + unitFiles.keys.filter { $0.hasSuffix(".timer") }) {
            let lower = timer.lowercased()
            if ["certbot", "acme", "lego", "letsencrypt"].contains(where: { lower.contains($0) }), isEnabled(timer) != false {
                found.append("systemd timer \(timer)")
            }
        }
        for line in cron {
            let lower = line.lowercased()
            if lower.contains("certbot") || lower.contains("acme.sh") || (lower.contains("lego") && lower.contains("renew")) {
                found.append("cron: \(line)")
            }
        }
        return found.sorted()
    }

    public var rebootCron: [String] { cron.filter { $0.hasPrefix("@reboot") } }

    /// Firewall services enabled at boot, and saved rule files.
    public var persistentFirewall: [String] {
        firewallText.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ")
            guard words.count >= 2 else { return nil }
            if words[0] == "file" { return "rules in \(words[1])" }
            return words[1] == "enabled" ? String(words[0]) : nil
        }
    }

    /// Real disks and network shares mounted now that /etc/fstab doesn't know about.
    public var mountsMissingFromFstab: [Mount] {
        let real: Set<String> = ["ext2", "ext3", "ext4", "xfs", "btrfs", "nfs", "nfs4", "cifs", "smb3", "fuse.sshfs", "vfat", "exfat", "ntfs", "ntfs3"]
        return mounts.filter { mount in
            real.contains(mount.type) && !fstab.contains(mount.target) && mount.target != "/"
                && !mount.target.hasPrefix("/var/lib/docker") && !mount.target.hasPrefix("/snap")
                && !mount.target.hasPrefix("/run") && !fstab.contains(mount.source)
        }
    }

    /// The Caddy / Traefik container, when the proxy runs in Docker.
    public func proxyContainer(_ server: WebSite.Server) -> Container? {
        containers.first { $0.image.lowercased().contains("\(server.rawValue)-proxy") }
            ?? containers.first { $0.image.lowercased().contains(server.rawValue) && !$0.image.lowercased().contains("docker-proxy") }
            ?? containers.first { $0.image.lowercased().contains(server.rawValue) }
    }

    /// Container a site's config came from ("docker:web:/etc/nginx/conf.d/x.conf").
    public func configContainer(of site: WebSite) -> Container? {
        guard let file = site.configFile, file.hasPrefix("docker:") else { return nil }
        let name = file.dropFirst("docker:".count).split(separator: ":").first.map(String.init) ?? ""
        return container(named: name)
    }

    /// "app", "shop-app-1", "shop_app_1" for a Docker network name like "app".
    public func container(named name: String) -> Container? {
        containers.first { $0.name == name }
            ?? containers.first { $0.name.hasSuffix("-\(name)-1") || $0.name.hasSuffix("_\(name)_1") }
    }

    public func container(publishing port: Int) -> Container? {
        containers.first { $0.hostPorts.contains(port) }
    }
}
