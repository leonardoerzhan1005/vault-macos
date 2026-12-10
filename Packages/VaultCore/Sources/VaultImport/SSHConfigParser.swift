import Foundation

/// One `Host` block of an OpenSSH client config.
public struct SSHConfigBlock: Sendable, Equatable {
    /// Patterns from the `Host` line, e.g. ["web-*", "!web-test"].
    public var patterns: [String]
    /// Lower-cased keyword → values, in file order. Repeated keywords (IdentityFile) keep all values.
    public var options: [(key: String, value: String)]

    public static func == (lhs: SSHConfigBlock, rhs: SSHConfigBlock) -> Bool {
        lhs.patterns == rhs.patterns && lhs.options.elementsEqual(rhs.options) { $0 == $1 }
    }
}

public struct SSHConfig: Sendable, Equatable {
    /// Options before the first Host line (apply to every host).
    public var global: [(key: String, value: String)]
    public var blocks: [SSHConfigBlock]
    /// `Include` paths found in the file. The sandbox cannot follow them without user consent.
    public var includes: [String]
    public var warnings: [String]

    public static func == (lhs: SSHConfig, rhs: SSHConfig) -> Bool {
        lhs.blocks == rhs.blocks && lhs.includes == rhs.includes && lhs.warnings == rhs.warnings
            && lhs.global.elementsEqual(rhs.global) { $0 == $1 }
    }

    /// Concrete aliases (no wildcards, no negation) in file order, without duplicates.
    public var concreteAliases: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for block in blocks {
            for pattern in block.patterns where !SSHConfigParser.isWildcard(pattern) && !pattern.hasPrefix("!") {
                if seen.insert(pattern).inserted { result.append(pattern) }
            }
        }
        return result
    }

    /// Effective options for `alias`, following ssh semantics: the first value obtained wins,
    /// except `IdentityFile`, which accumulates.
    public func resolve(_ alias: String) -> ResolvedHost {
        var values: [String: String] = [:]
        var identityFiles: [String] = []

        func apply(_ options: [(key: String, value: String)]) {
            for (key, value) in options {
                if key == "identityfile" {
                    identityFiles.append(value)
                } else if values[key] == nil {
                    values[key] = value
                }
            }
        }

        apply(global)
        for block in blocks where SSHConfigParser.matches(alias, patterns: block.patterns) {
            apply(block.options)
        }
        return ResolvedHost(
            alias: alias,
            hostName: values["hostname"].map { $0.replacingOccurrences(of: "%h", with: alias) } ?? alias,
            user: values["user"],
            port: values["port"].flatMap(Int.init),
            identityFiles: identityFiles,
            proxyJump: values["proxyjump"],
            options: values)
    }
}

public struct ResolvedHost: Sendable, Equatable {
    public let alias: String
    public let hostName: String
    public let user: String?
    public let port: Int?
    public let identityFiles: [String]
    public let proxyJump: String?
    public let options: [String: String]
}

public enum SSHConfigParser {
    public static func parse(_ text: String) -> SSHConfig {
        var config = SSHConfig(global: [], blocks: [], includes: [], warnings: [])
        var current: SSHConfigBlock?
        var inMatch = false

        func flush() {
            if let block = current { config.blocks.append(block) }
            current = nil
        }

        for (index, rawLine) in text.components(separatedBy: .newlines).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let pair = splitKeyword(line) else {
                config.warnings.append("Line \(index + 1): cannot parse")
                continue
            }
            let (keyword, value) = pair
            switch keyword {
            case "host":
                flush()
                inMatch = false
                current = SSHConfigBlock(patterns: tokenize(value), options: [])
            case "match":
                flush()
                inMatch = true
                config.warnings.append("Line \(index + 1): Match blocks are skipped")
            case "include":
                config.includes.append(contentsOf: tokenize(value))
            default:
                if inMatch { continue }
                let cleaned = unquote(value)
                if current != nil {
                    current?.options.append((keyword, cleaned))
                } else {
                    config.global.append((keyword, cleaned))
                }
            }
        }
        flush()
        return config
    }

    /// "Keyword value", "Keyword=value", "Keyword = value". Keyword is lower-cased.
    static func splitKeyword(_ line: String) -> (String, String)? {
        guard let separator = line.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" }) else { return nil }
        let keyword = line[..<separator].lowercased()
        var rest = line[separator...].drop(while: { $0 == " " || $0 == "\t" })
        if rest.first == "=" { rest = rest.dropFirst().drop(while: { $0 == " " || $0 == "\t" }) }
        // Strip trailing comments that are not inside quotes.
        let value = stripTrailingComment(String(rest)).trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty, !value.isEmpty else { return nil }
        return (keyword, value)
    }

    static func stripTrailingComment(_ value: String) -> String {
        var inQuotes = false
        var previous: Character = " "
        for (offset, char) in value.enumerated() {
            if char == "\"" { inQuotes.toggle() }
            if char == "#", !inQuotes, previous == " " || previous == "\t" {
                return String(value.prefix(offset))
            }
            previous = char
        }
        return value
    }

    /// Splits on whitespace, honoring double quotes.
    static func tokenize(_ value: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for char in value {
            if char == "\"" {
                inQuotes.toggle()
            } else if (char == " " || char == "\t") && !inQuotes {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    static func unquote(_ value: String) -> String {
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    static func isWildcard(_ pattern: String) -> Bool {
        pattern.contains("*") || pattern.contains("?")
    }

    /// ssh_config(5) pattern list: any positive match and no negated match.
    static func matches(_ host: String, patterns: [String]) -> Bool {
        var matched = false
        for pattern in patterns {
            if pattern.hasPrefix("!") {
                if glob(String(pattern.dropFirst()), host) { return false }
            } else if glob(pattern, host) {
                matched = true
            }
        }
        return matched
    }

    /// Case-insensitive glob with `*` and `?`.
    static func glob(_ pattern: String, _ text: String) -> Bool {
        let p = Array(pattern.lowercased()), t = Array(text.lowercased())
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count, p[pi] == "?" || p[pi] == t[ti] {
                pi += 1; ti += 1
            } else if pi < p.count, p[pi] == "*" {
                star = pi; mark = ti; pi += 1
            } else if star >= 0 {
                pi = star + 1; mark += 1; ti = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
