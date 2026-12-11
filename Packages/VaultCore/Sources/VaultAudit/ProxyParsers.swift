import Foundation

/// Sites served by Caddy and Traefik (config files and Docker labels), and the server's
/// own IP addresses.
extension AuditParsers {
    // MARK: Caddy

    /// Site blocks from Caddyfiles ("# configuration file <path>:" separates files).
    public static func caddySites(_ text: String) -> [WebSite] {
        var sites: [WebSite] = []
        var file: String?
        var depth = 0
        var current: WebSite?
        var bracedSite = false
        var skipping = false          // global options or a snippet

        func finish() {
            if let site = current, !site.ports.isEmpty { sites.append(site) }
            current = nil
        }

        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.hasPrefix("# configuration file ") {
                finish()
                file = String(raw.dropFirst("# configuration file ".count)).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
                depth = 0
                skipping = false
                continue
            }
            let line = stripCaddyComment(raw).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let opens = line.hasSuffix("{")

            if line.hasPrefix("}") {
                depth = max(0, depth - 1)
                if depth == 0 {
                    if skipping { skipping = false } else if bracedSite { finish() }
                }
                continue
            }

            if depth == 0 {
                let head = opens ? String(line.dropLast()).trimmingCharacters(in: .whitespaces) : line
                if head.isEmpty || head.hasPrefix("(") {
                    if opens { skipping = true; depth = 1 }
                    continue
                }
                if head.hasPrefix("import ") && !opens { continue }
                if opens {
                    finish()
                    current = caddySite(addresses: head, file: file)
                    bracedSite = true
                    depth = 1
                    continue
                }
                if current == nil {
                    // A Caddyfile with one site may leave out the braces.
                    current = caddySite(addresses: head, file: file)
                    bracedSite = false
                    continue
                }
            }

            if !skipping, var site = current {
                let words = tokenizeNginx(opens ? String(line.dropLast()) : line)
                let args = words.dropFirst().filter { !$0.hasPrefix("@") && $0 != "*" }
                switch words.first {
                case "reverse_proxy":
                    site.proxyTargets += args.filter { !$0.hasPrefix("/") && $0 != "to" }.map(caddyUpstream)
                case "php_fastcgi":
                    if let target = args.first(where: { !$0.hasPrefix("/") }) { site.proxyTargets.append(caddyUpstream(target)) }
                case "root":
                    site.root = args.last
                default:
                    break
                }
                current = site
            }
            if opens { depth += 1 }
        }
        finish()
        return sites
    }

    /// "a.com, https://b.com:8443 :80" → one site with all names and ports.
    static func caddySite(addresses: String, file: String?) -> WebSite {
        var site = WebSite(server: .caddy, names: [], ports: [], ssl: false, root: nil, proxyTargets: [], configFile: file)
        for address in addresses.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\t" }).map(String.init) where !address.isEmpty {
            var rest = Substring(address)
            var scheme: String?
            if let range = rest.range(of: "://") {
                scheme = String(rest[..<range.lowerBound]).lowercased()
                rest = rest[range.upperBound...]
            }
            if let slash = rest.firstIndex(of: "/") { rest = rest[..<slash] }
            var host = String(rest)
            var port: Int?
            if let colon = rest.lastIndex(of: ":"), !rest.hasSuffix("]"), let value = Int(rest[rest.index(after: colon)...]) {
                port = value
                host = String(rest[..<colon])
            }
            let isName = !host.isEmpty && host != "localhost" && host.contains(".") && !host.allSatisfy({ $0.isNumber || $0 == "." })
            let tls: Bool
            switch scheme {
            case "https": tls = true
            case "http": tls = false
            default: tls = isName && (port.map { $0 != 80 } ?? true)
            }
            let finalPort = port ?? (tls ? 443 : 80)
            if !host.isEmpty, !site.names.contains(host) { site.names.append(host) }
            if !site.ports.contains(finalPort) { site.ports.append(finalPort) }
            if tls { site.ssl = true }
        }
        return site
    }

    /// "localhost:3000" stays; "app:8080" stays (a container name); "3000" → "localhost:3000".
    static func caddyUpstream(_ value: String) -> String {
        Int(value) != nil ? "localhost:\(value)" : value
    }

    private static func stripCaddyComment<S: StringProtocol>(_ line: S) -> String {
        var result = ""
        var previous: Character = " "
        var quoted = false
        for character in line {
            if character == "\"" { quoted.toggle() }
            if character == "#", !quoted, previous == " " || previous == "\t" { break }
            result.append(character)
            previous = character
        }
        return result
    }

    // MARK: Docker labels (Traefik, caddy-docker-proxy)

    /// "/container<TAB>key=value" lines from `docker inspect`.
    public static func labelSites(_ text: String) -> [WebSite] {
        struct Router { var rule = ""; var tls = false; var entrypoints = "" }
        var routers: [String: [String: Router]] = [:]        // container → router → settings
        var servicePorts: [String: String] = [:]             // container → port
        var caddy: [String: [String: String]] = [:]          // container → caddy key → value
        var env: [String: [String: String]] = [:]            // container → VIRTUAL_HOST etc. (nginx-proxy)
        var order: [String] = []

        for line in text.split(separator: "\n") {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let container = String(line[..<tab]).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let pair = line[line.index(after: tab)...]
            guard let equals = pair.firstIndex(of: "=") else { continue }
            let key = String(pair[..<equals])
            let value = String(pair[pair.index(after: equals)...])
            if !order.contains(container) { order.append(container) }
            if key.hasPrefix("traefik.http.routers.") {
                let parts = key.dropFirst("traefik.http.routers.".count).split(separator: ".", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                var router = routers[container, default: [:]][parts[0], default: Router()]
                switch parts[1] {
                case "rule": router.rule = value
                case "tls": router.tls = router.tls || value.lowercased() == "true"
                case "tls.certresolver": router.tls = true
                case "entrypoints": router.entrypoints = value.lowercased()
                default: break
                }
                routers[container, default: [:]][parts[0]] = router
            } else if key.hasPrefix("traefik.http.services."), key.hasSuffix(".loadbalancer.server.port") {
                servicePorts[container] = value
            } else if key.hasPrefix("env:") {
                env[container, default: [:]][String(key.dropFirst(4))] = value
            } else if key.hasPrefix("caddy") {
                caddy[container, default: [:]][key] = value
            }
        }

        var sites: [WebSite] = []
        func add(_ site: WebSite) {
            if let index = sites.firstIndex(where: { $0.names == site.names && $0.configFile == site.configFile }) {
                sites[index].ports = Array(Set(sites[index].ports + site.ports)).sorted()
                sites[index].ssl = sites[index].ssl || site.ssl
            } else {
                sites.append(site)
            }
        }
        for container in order {
            let target = "container:\(container)" + (servicePorts[container].map { ":\($0)" } ?? "")
            let origin = "label:\(container)"
            for name in (routers[container] ?? [:]).keys.sorted() {
                guard let router = routers[container]?[name] else { continue }
                let hosts = hostsInRule(router.rule)
                guard !hosts.isEmpty else { continue }
                let tls = router.tls || ["websecure", "https", "443"].contains { router.entrypoints.contains($0) }
                add(WebSite(server: .traefik, names: hosts, ports: [tls ? 443 : 80], ssl: tls, root: nil,
                            proxyTargets: [target], configFile: origin))
            }
            for (key, value) in caddy[container] ?? [:] where !key.contains(".") {
                var site = caddySite(addresses: value, file: origin)
                guard !site.names.isEmpty else { continue }
                site.proxyTargets = [target]
                add(site)
            }
            // nginx-proxy (and acme-companion): VIRTUAL_HOST=a.com,b.com
            if let hosts = env[container]?["VIRTUAL_HOST"] {
                let names = hosts.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let tls = env[container]?["LETSENCRYPT_HOST"].map { !$0.isEmpty } ?? false
                let port = env[container]?["VIRTUAL_PORT"]
                if !names.isEmpty {
                    add(WebSite(server: .nginx, names: names, ports: tls ? [80, 443] : [80], ssl: tls, root: nil,
                                proxyTargets: ["container:\(container)" + (port.map { ":\($0)" } ?? "")], configFile: origin))
                }
            }
        }
        return sites
    }

    /// Lines with Host(...) rules from Traefik's file provider.
    public static func traefikFileSites(_ text: String) -> [WebSite] {
        var sites: [WebSite] = []
        for line in text.split(separator: "\n") {
            let hosts = hostsInRule(String(line))
            guard !hosts.isEmpty, !sites.contains(where: { $0.names == hosts }) else { continue }
            // The file doesn't say which entrypoint; Traefik setups almost always serve HTTPS.
            sites.append(WebSite(server: .traefik, names: hosts, ports: [443], ssl: true, root: nil,
                                 proxyTargets: [], configFile: "/etc/traefik"))
        }
        return sites
    }

    /// "Host(`a.com`) || Host(`b.com`, `c.com`)" → [a.com, b.com, c.com]. HostRegexp is skipped.
    static func hostsInRule(_ rule: String) -> [String] {
        var hosts: [String] = []
        var rest = Substring(rule)
        while let range = rest.range(of: "Host(") {
            let before = rest[..<range.lowerBound]
            rest = rest[range.upperBound...]
            if before.last.map({ $0.isLetter }) == true { continue }   // "XHost(" is something else
            guard let close = rest.firstIndex(of: ")") else { break }
            let inside = rest[..<close]
            for piece in inside.split(whereSeparator: { "`\"', ".contains($0) }) where piece.contains(".") {
                let host = String(piece)
                if !hosts.contains(host) { hosts.append(host) }
            }
            rest = rest[close...]
        }
        return hosts
    }

    // MARK: Addresses

    /// The server's own public-ish IPs (loopback and link-local dropped).
    public static func addresses(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: { $0 == "\n" || $0 == " " }).map { String($0).lowercased() }.filter { address in
            !address.isEmpty && !address.hasPrefix("127.") && address != "::1" && !address.hasPrefix("fe80:")
                && (address.contains(".") || address.contains(":"))
        })
    }
}

extension AuditParsers {
    // MARK: Apache config files

    /// <VirtualHost> blocks read straight from the config files (grep of the relevant
    /// directives, "# configuration file <path>:" between files). Works when
    /// `apachectl -S` can't run (not root, panel layouts) and adds roots and proxies.
    public static func apacheFileSites(_ text: String) -> [WebSite] {
        var sites: [WebSite] = []
        var file: String?
        var current: WebSite?
        func finish() {
            if let site = current, !site.names.isEmpty {
                if let index = sites.firstIndex(where: { $0.names.first == site.names.first && Set($0.ports) == Set(site.ports) }) {
                    sites[index].names += site.names.filter { !sites[index].names.contains($0) }
                } else {
                    sites.append(site)
                }
            }
            current = nil
        }
        for raw in text.split(separator: "\n") {
            if raw.hasPrefix("# configuration file ") {
                finish()
                file = String(raw.dropFirst("# configuration file ".count)).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
                continue
            }
            let line = raw.trimmingCharacters(in: .whitespaces)
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            guard let directive = words.first?.lowercased() else { continue }
            let args = Array(words.dropFirst())
            switch directive {
            case "<virtualhost":
                finish()
                let ports = args.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ">")) }.compactMap { listenPort($0) }
                current = WebSite(server: .apache, names: [], ports: ports.isEmpty ? [80] : Array(Set(ports)).sorted(),
                                  ssl: ports.contains(443), root: nil, proxyTargets: [], configFile: file)
            case "</virtualhost>":
                finish()
            case "servername":
                guard var site = current, let value = args.first else { continue }
                let name = apacheName(value)
                if !name.isEmpty, !site.names.contains(name) { site.names.insert(name, at: 0) }
                current = site
            case "serveralias":
                guard var site = current else { continue }
                for value in args {
                    let name = apacheName(value)
                    if !name.isEmpty, !site.names.contains(name) { site.names.append(name) }
                }
                current = site
            case "documentroot":
                current?.root = args.first
            case "proxypass":
                if args.count >= 2, args[1] != "!" { current?.proxyTargets.append(args[1]) }
            case "sslengine":
                if args.first?.lowercased() == "on" { current?.ssl = true }
            case "sslcertificatefile":
                current?.ssl = true
            default:
                break
            }
        }
        finish()
        return sites
    }

    /// "https://www.a.com:443" → "www.a.com".
    static func apacheName(_ value: String) -> String {
        var rest = Substring(value)
        if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
        if let colon = rest.lastIndex(of: ":"), Int(rest[rest.index(after: colon)...]) != nil { rest = rest[..<colon] }
        return String(rest).lowercased()
    }

    /// Both sources together: file blocks (with roots and proxies) first, then what only
    /// `apachectl -S` knows; the same name on an overlapping port is one site.
    public static func mergeApache(files: [WebSite], running: [WebSite]) -> [WebSite] {
        var sites = files
        for site in running {
            guard let name = site.names.first else { continue }
            if let index = sites.firstIndex(where: { $0.names.contains(name) && !Set($0.ports).isDisjoint(with: site.ports) }) {
                sites[index].names += site.names.filter { !sites[index].names.contains($0) }
            } else {
                sites.append(site)
            }
        }
        // One row per domain: a.kz.conf (:80) and a.kz-le-ssl.conf (:443) are the same site.
        var combined: [WebSite] = []
        for site in sites {
            if let name = site.names.first, let index = combined.firstIndex(where: { $0.names.first == name }) {
                combined[index].names += site.names.filter { !combined[index].names.contains($0) }
                combined[index].ports = Array(Set(combined[index].ports + site.ports)).sorted()
                combined[index].ssl = combined[index].ssl || site.ssl
                combined[index].root = combined[index].root ?? site.root
                combined[index].proxyTargets += site.proxyTargets.filter { !combined[index].proxyTargets.contains($0) }
            } else {
                combined.append(site)
            }
        }
        return combined
    }

    /// The reason `apachectl -S` printed nothing useful, if it said one.
    public static func apacheError(_ text: String) -> String? {
        text.split(separator: "\n").first { line in
            let lower = line.lowercased()
            return lower.contains("permission denied") || lower.contains("syntax error") || lower.contains("could not open")
                || lower.contains("ah00526") || lower.contains("must be run as root")
                || lower.contains("does not exist or is empty") || lower.contains("action '-s' failed")
        }.map { String($0).trimmingCharacters(in: .whitespaces) }
    }
}
