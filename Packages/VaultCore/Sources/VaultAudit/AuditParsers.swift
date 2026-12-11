import Foundation

// Parsers for the sections of `AuditScript`. Each is forgiving: unknown lines are skipped,
// missing tools give empty results.

public struct WebSite: Sendable, Hashable, Identifiable {
    public enum Server: String, Sendable {
        case nginx, apache, caddy, traefik
        public var displayName: String {
            switch self {
            case .nginx: "nginx"
            case .apache: "Apache"
            case .caddy: "Caddy"
            case .traefik: "Traefik"
            }
        }
    }
    public var server: Server
    /// server_name / ServerName + aliases; "_" and empty names dropped.
    public var names: [String]
    public var ports: [Int]
    public var ssl: Bool
    public var root: String?
    public var proxyTargets: [String]
    public var configFile: String?
    public var id: String { "\(server.rawValue)|\(configFile ?? "")|\(names.joined(separator: ","))|\(ports.map(String.init).joined(separator: ","))" }

    /// Name to show and to probe: the first real domain.
    public var primaryName: String? {
        names.first { !$0.hasPrefix("*") && !$0.hasPrefix("~") && $0 != "localhost" && $0.contains(".") }
            ?? names.first
    }
}

public struct Container: Sendable, Hashable, Identifiable {
    public var name: String
    public var image: String
    public var state: String
    public var statusText: String
    public var ports: String
    public var composeProject: String?
    public var restartPolicy: String?
    public var id: String { name }
    public var isRunning: Bool { state == "running" || (state.isEmpty && statusText.hasPrefix("Up")) }
    /// Host ports published by the container ("0.0.0.0:8080->80/tcp" → 8080).
    public var hostPorts: [Int] {
        ports.split(separator: ",").compactMap { mapping in
            guard let arrow = mapping.range(of: "->") else { return nil }
            let host = mapping[..<arrow.lowerBound]
            guard let colon = host.lastIndex(of: ":") else { return nil }
            return Int(host[host.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
    }
    public var restartsAtBoot: Bool { ["always", "unless-stopped"].contains(restartPolicy ?? "") }
}

public struct Listener: Sendable, Hashable, Identifiable {
    public var address: String
    public var port: Int
    public var process: String?
    public var pid: Int?
    public var id: String { "\(address):\(port)" }
    public var isLocalOnly: Bool { address.hasPrefix("127.") || address == "[::1]" || address == "::1" || address.hasPrefix("localhost") }
}

public struct ProcessEntry: Sendable, Hashable {
    public var pid: Int
    public var unit: String?
    public var user: String
    public var command: String
}

public struct Mount: Sendable, Hashable {
    public var target: String
    public var source: String
    public var type: String
}

public enum AuditParsers {
    // MARK: nginx

    /// Server blocks from `nginx -T` (or the concatenated config files).
    public static func nginxSites(_ text: String) -> [WebSite] {
        var sites: [WebSite] = []
        var file: String?
        var tokens: [(String, String?)] = []   // token, file
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("# configuration file ") {
                file = String(line.dropFirst("# configuration file ".count)).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
                continue
            }
            for token in tokenizeNginx(line) { tokens.append((token, file)) }
        }
        // Walk blocks: track a stack of block names; collect directives inside "server".
        var stack: [String] = []
        var statement: [String] = []
        var current: WebSite?
        var serverDepth: Int?
        for (token, tokenFile) in tokens {
            switch token {
            case "{":
                let name = statement.first ?? ""
                stack.append(name)
                if name == "server", serverDepth == nil, stack.dropLast().last == "http" || stack.count == 1 {
                    serverDepth = stack.count
                    current = WebSite(server: .nginx, names: [], ports: [], ssl: false, root: nil, proxyTargets: [], configFile: tokenFile)
                }
                statement = []
            case "}":
                if let depth = serverDepth, stack.count == depth, let site = current {
                    var finished = site
                    if finished.ports.isEmpty { finished.ports = [80] }
                    sites.append(finished)
                    current = nil
                    serverDepth = nil
                }
                if !stack.isEmpty { stack.removeLast() }
                statement = []
            case ";":
                if let depth = serverDepth, var site = current, let directive = statement.first {
                    let args = Array(statement.dropFirst())
                    let atServerLevel = stack.count == depth
                    switch directive {
                    case "listen" where atServerLevel:
                        if let port = listenPort(args.first ?? "") { site.ports.append(port) }
                        if args.contains("ssl") || args.contains("quic") { site.ssl = true }
                    case "server_name" where atServerLevel:
                        site.names += args.filter { $0 != "_" && !$0.isEmpty && $0 != "\"\"" }
                    case "root" where atServerLevel:
                        site.root = args.first
                    case "ssl_certificate":
                        site.ssl = true
                    case "ssl" where args.first == "on":
                        site.ssl = true
                    case "proxy_pass", "fastcgi_pass", "uwsgi_pass", "grpc_pass":
                        if let target = args.first { site.proxyTargets.append(target) }
                    default:
                        break
                    }
                    current = site
                }
                statement = []
            default:
                statement.append(token)
            }
        }
        return sites
    }

    static func tokenizeNginx<S: StringProtocol>(_ line: S) -> [String] {
        var tokens: [String] = []
        var word = ""
        var quote: Character?
        func flush() { if !word.isEmpty { tokens.append(word); word = "" } }
        for character in line {
            if let open = quote {
                if character == open { quote = nil; tokens.append(word); word = "" } else { word.append(character) }
                continue
            }
            switch character {
            case "#": flush(); return tokens
            case "\"", "'": flush(); quote = character
            case "{", "}", ";": flush(); tokens.append(String(character))
            case " ", "\t", "\r": flush()
            default: word.append(character)
            }
        }
        flush()
        return tokens
    }

    /// "443", "[::]:443", "127.0.0.1:8080", "unix:/x" → port.
    static func listenPort(_ value: String) -> Int? {
        if value.hasPrefix("unix:") { return nil }
        if let port = Int(value) { return port }
        if let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]) { return port }
        return value.contains(".") ? 80 : nil
    }

    // MARK: Apache

    /// Virtual hosts from `apachectl -S`.
    public static func apacheSites(_ text: String) -> [WebSite] {
        var sites: [WebSite] = []
        func add(name: String, port: Int, file: String?) {
            if let index = sites.firstIndex(where: { $0.names.first == name && $0.configFile == file }) {
                if !sites[index].ports.contains(port) { sites[index].ports.append(port) }
                return
            }
            sites.append(WebSite(server: .apache, names: [name], ports: [port], ssl: port == 443, root: nil, proxyTargets: [], configFile: file))
        }
        var lastIndex: Int?
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard !words.isEmpty else { continue }
            if words[0] == "alias", words.count > 1, let lastIndex {
                sites[lastIndex].names.append(words[1])
                continue
            }
            if words[0] == "port", words.count >= 4, words[2] == "namevhost", let port = Int(words[1]) {
                add(name: words[3], port: port, file: fileFromParens(line))
                lastIndex = sites.indices.last
                continue
            }
            if words[0] == "default", words.count >= 3, words[1] == "server" { continue }
            // "*:80   example.org (/etc/apache2/sites-enabled/000-default.conf:1)" or "*:443 is a NameVirtualHost"
            if words[0].contains(":"), let port = listenPort(words[0]) {
                if words.count >= 2, words[1] != "is", let file = fileFromParens(line) {
                    add(name: words[1], port: port, file: file)
                    lastIndex = sites.indices.last
                }
                continue
            }
        }
        return sites
    }

    private static func fileFromParens(_ line: String) -> String? {
        guard let open = line.lastIndex(of: "("), let close = line.lastIndex(of: ")"), open < close else { return nil }
        let inside = line[line.index(after: open)..<close]
        if let colon = inside.lastIndex(of: ":"), Int(inside[inside.index(after: colon)...]) != nil {
            return String(inside[..<colon])
        }
        return String(inside)
    }

    // MARK: Docker

    public static func containers(_ text: String, restart: String) -> (containers: [Container], error: String?) {
        var policies: [String: String] = [:]
        for line in restart.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { continue }
            policies[String(parts[0]).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))] = String(parts[1])
        }
        var result: [Container] = []
        var error: String?
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 4 else {
                let lower = line.lowercased()
                if lower.contains("permission denied") || lower.contains("cannot connect") || lower.contains("is the docker daemon running") {
                    error = String(line)
                }
                continue
            }
            let project = parts.count > 5 && !parts[5].isEmpty ? parts[5] : nil
            result.append(Container(name: parts[0], image: parts[1], state: parts[2], statusText: parts[3], ports: parts.count > 4 ? parts[4] : "",
                                    composeProject: project, restartPolicy: policies[parts[0]]))
        }
        return (result, error)
    }

    // MARK: Sockets and processes

    public static func listeners(_ text: String) -> [Listener] {
        var result: [Listener] = []
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard !words.isEmpty else { continue }
            var local: String?
            var processPart: String?
            if words[0] == "LISTEN", words.count >= 4 {
                local = words[3]
                processPart = words.first { $0.hasPrefix("users:") }
            } else if words[0].hasPrefix("tcp"), words.count >= 6, words.contains("LISTEN") {
                local = words[3]
                processPart = words.last
            }
            guard let local, let colon = local.lastIndex(of: ":"), let port = Int(local[local.index(after: colon)...]) else { continue }
            var address = String(local[..<colon])
            if let percent = address.firstIndex(of: "%") { address = String(address[..<percent]) }
            var listener = Listener(address: address, port: port, process: nil, pid: nil)
            if let processPart {
                if processPart.hasPrefix("users:") {
                    // users:(("nginx",pid=1234,fd=6),...)
                    if let start = processPart.range(of: "((\""), let end = processPart[start.upperBound...].firstIndex(of: "\"") {
                        listener.process = String(processPart[start.upperBound..<end])
                    }
                    if let pidRange = processPart.range(of: "pid=") {
                        listener.pid = Int(processPart[pidRange.upperBound...].prefix { $0.isNumber })
                    }
                } else if let slash = processPart.firstIndex(of: "/") {
                    // netstat: 812/sshd
                    listener.pid = Int(processPart[..<slash])
                    listener.process = String(processPart[processPart.index(after: slash)...])
                }
            }
            if !result.contains(where: { $0.address == listener.address && $0.port == listener.port }) { result.append(listener) }
        }
        return result
    }

    public static func processes(_ text: String) -> [Int: ProcessEntry] {
        var result: [Int: ProcessEntry] = [:]
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard words.count >= 3, let pid = Int(words[0]) else { continue }
            if words.count >= 4, words[1] == "-" || words[1].contains(".") {
                result[pid] = ProcessEntry(pid: pid, unit: words[1] == "-" ? nil : words[1], user: words[2], command: words[3...].joined(separator: " "))
            } else {
                result[pid] = ProcessEntry(pid: pid, unit: nil, user: words[1], command: words[2...].joined(separator: " "))
            }
        }
        return result
    }

    // MARK: systemd

    /// "nginx.service enabled enabled" → ["nginx.service": "enabled"].
    public static func unitFiles(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ", omittingEmptySubsequences: true)
            if words.count >= 2 { result[String(words[0])] = String(words[1]) }
        }
        return result
    }

    public static func runningUnits(_ text: String) -> Set<String> {
        Set(text.split(separator: "\n").compactMap { line in
            line.split(separator: " ", omittingEmptySubsequences: true).first.map(String.init)
        }.filter { $0.contains(".") })
    }

    public static func timerUnits(_ text: String) -> [String] {
        text.split(separator: "\n").flatMap { line in
            line.split(separator: " ", omittingEmptySubsequences: true).filter { $0.hasSuffix(".timer") }.map(String.init)
        }
    }

    // MARK: Files

    public static func cronLines(_ text: String) -> [String] {
        // Skip comments and variable lines such as MAILTO=… or PATH=….
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { line in
            guard !line.isEmpty, !line.hasPrefix("#") else { return false }
            let name = line.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            return !(name.count > 0 && line.dropFirst(name.count).hasPrefix("="))
        }
    }

    public static func fstabTargets(_ text: String) -> Set<String> {
        Set(text.split(separator: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
            let words = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            return words.count >= 2 ? unescapeMount(String(words[1])) : nil
        })
    }

    public static func mounts(_ text: String) -> [Mount] {
        text.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard words.count >= 3 else { return nil }
            // findmnt prints exactly TARGET SOURCE FSTYPE; /proc/mounts has six columns.
            if words.count == 3 {
                return Mount(target: unescapeMount(words[0]), source: words[1], type: words[2])
            }
            return Mount(target: unescapeMount(words[1]), source: words[0], type: words[2])
        }
    }

    static func unescapeMount(_ value: String) -> String {
        value.replacingOccurrences(of: "\\x20", with: " ").replacingOccurrences(of: "\\040", with: " ")
    }
}
