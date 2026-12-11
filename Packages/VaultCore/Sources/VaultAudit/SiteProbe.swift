import Foundation
import Network
import Security

/// Asks a site for its front page from this Mac (plain TCP/TLS via Network.framework, so
/// App Transport Security doesn't block plain-HTTP sites) and reads the TLS certificate:
/// expiry date and whether macOS trusts it.
public enum SiteProbe {
    public static func check(host: String, port: Int, tls: Bool, timeout: TimeInterval = 8) async -> SiteCheck {
        async let addresses = resolve(host)
        var result = await connect(host: host, port: port, tls: tls, timeout: timeout)
        result.addresses = await addresses
        return result
    }

    /// IP addresses a name resolves to on this Mac (numeric strings; empty if it doesn't).
    public static func resolve(_ host: String) async -> [String] {
        // getaddrinfo blocks (seconds, for a dead DNS server): keep it off Swift's
        // cooperative thread pool, which has only one thread per core.
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: lookup(host))
            }
        }
    }

    private static func lookup(_ host: String) -> [String] {
        do {
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            var list: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
            defer { freeaddrinfo(first) }
            var found: [String] = []
            var cursor: UnsafeMutablePointer<addrinfo>? = first
            while let entry = cursor {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen, &buffer, socklen_t(buffer.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let address = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).lowercased()
                    if !found.contains(address) { found.append(address) }
                }
                cursor = entry.pointee.ai_next
            }
            return found
        }
    }

    private static func connect(host: String, port: Int, tls: Bool, timeout: TimeInterval) async -> SiteCheck {
        let defaultPort = tls ? 443 : 80
        let url = "\(tls ? "https" : "http")://\(host)\(port == defaultPort ? "" : ":\(port)")"
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), !host.isEmpty else {
            return SiteCheck(url: url, error: "invalid address")
        }
        let state = ProbeState(url: url, host: host)
        let parameters: NWParameters
        if tls {
            let options = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(options.securityProtocolOptions, host)
            sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, trustRef, complete in
                state.inspect(sec_trust_copy_ref(trustRef).takeRetainedValue())
                // Keep going even if untrusted: the HTTP answer is still worth knowing.
                complete(true)
            }, DispatchQueue.global(qos: .userInitiated))
            parameters = NWParameters(tls: options)
        } else {
            parameters = .tcp
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        return await withCheckedContinuation { continuation in
            state.begin(continuation)
            connection.stateUpdateHandler = { update in
                switch update {
                case .ready:
                    let request = "GET / HTTP/1.1\r\nHost: \(host)\r\nUser-Agent: Vault-Audit\r\nAccept: */*\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(request.utf8), completion: .contentProcessed { error in
                        if let error { state.finish(error: error.localizedDescription); connection.cancel() }
                    })
                    connection.receive(minimumIncompleteLength: 12, maximumLength: 4096) { data, _, _, error in
                        if let data, let status = Self.status(fromResponse: data) {
                            state.finish(status: status, server: Self.header("server", in: data))
                        } else {
                            state.finish(error: error?.localizedDescription ?? "no HTTP answer")
                        }
                        connection.cancel()
                    }
                case .failed(let error), .waiting(let error):
                    state.finish(error: Self.describe(error))
                    connection.cancel()
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue.global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.finish(error: "no answer within \(Int(timeout)) s")
                connection.cancel()
            }
        }
    }

    /// "HTTP/1.1 301 Moved Permanently" → 301.
    static func status(fromResponse data: Data) -> Int? {
        guard let text = String(data: data.prefix(64), encoding: .ascii) ?? String(data: data.prefix(64), encoding: .utf8),
              text.hasPrefix("HTTP/") else { return nil }
        let parts = text.split(separator: " ")
        return parts.count >= 2 ? Int(parts[1]) : nil
    }

    /// Value of a response header ("Server: cloudflare" → "cloudflare").
    static func header(_ name: String, in data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        for line in text.components(separatedBy: "\r\n").dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            if line[..<colon].lowercased() == name.lowercased() {
                return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func describe(_ error: NWError) -> String {
        switch error {
        case .dns: "the domain doesn’t resolve (DNS)"
        case .posix(let code) where code == .ECONNREFUSED: "connection refused"
        case .posix(let code) where code == .ETIMEDOUT: "timed out"
        case .tls(let status): "TLS error \(status)"
        default: error.localizedDescription
        }
    }

    /// Expiry of a certificate (nil if it can't be read).
    static func expiry(of certificate: SecCertificate) -> Date? {
        let keys = [kSecOIDX509V1ValidityNotAfter] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let entry = values[kSecOIDX509V1ValidityNotAfter as String] as? [String: Any],
              let number = entry[kSecPropertyKeyValue as String] as? NSNumber else { return nil }
        return Date(timeIntervalSinceReferenceDate: number.doubleValue)
    }
}

/// Collects the probe's result from Network.framework callbacks (any queue) and resumes once.
private final class ProbeState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<SiteCheck, Never>?
    private var result: SiteCheck
    private var done = false
    private let host: String

    init(url: String, host: String) {
        result = SiteCheck(url: url)
        self.host = host
    }

    func begin(_ continuation: CheckedContinuation<SiteCheck, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func inspect(_ trust: SecTrust) {
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
        var error: CFError?
        let trusted = SecTrustEvaluateWithError(trust, &error)
        let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        let expiry = leaf.flatMap(SiteProbe.expiry(of:))
        let issuer = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]).flatMap { chain in
            chain.count > 1 ? SecCertificateCopySubjectSummary(chain[1]) as String? : nil
        }
        lock.withLock {
            result.certificateExpiry = expiry
            result.certificateIssuer = issuer
            if !trusted { result.certificateError = error.map { CFErrorCopyDescription($0) as String } ?? "not trusted" }
        }
    }

    func finish(status: Int, server: String?) {
        complete {
            $0.httpStatus = status
            $0.serverHeader = server
        }
    }

    func finish(error: String) { complete { $0.error = error } }

    private func complete(_ change: (inout SiteCheck) -> Void) {
        let resume: (CheckedContinuation<SiteCheck, Never>, SiteCheck)? = lock.withLock {
            guard !done, let continuation else { return nil }
            done = true
            change(&result)
            return (continuation, result)
        }
        if let resume { resume.0.resume(returning: resume.1) }
    }
}
