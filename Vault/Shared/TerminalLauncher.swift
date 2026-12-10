import AppKit
import Foundation
import VaultModels
import VaultSFTP

enum TerminalApp: String, CaseIterable, Identifiable {
    case terminal
    case iTerm

    static let key = "terminalApp"

    var id: String { rawValue }
    var title: String { self == .terminal ? "Terminal" : "iTerm2" }

    var url: URL? {
        switch self {
        case .terminal:
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        case .iTerm:
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.googlecode.iterm2")
        }
    }

    static var preferred: TerminalApp {
        let stored = TerminalApp(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .terminal
        return stored.url == nil ? .terminal : stored
    }
}

/// "Open in Terminal": writes a one-shot .command script (deleted as it runs) that
/// starts `ssh` in the chosen folder, and opens it with Terminal or iTerm2.
@MainActor
enum TerminalLauncher {
    /// `ssh user@host` for the clipboard; nil when the host or user could inject shell syntax.
    static func sshCommand(for endpoint: SSHEndpoint) -> String? {
        guard isSafe(endpoint.host), isSafe(endpoint.username) else { return nil }
        var arguments = ["ssh"]
        if endpoint.port != 22 { arguments += ["-p", String(endpoint.port)] }
        arguments.append("\(endpoint.username)@\(endpoint.host)")
        return arguments.joined(separator: " ")
    }

    static func openSSH(endpoint: SSHEndpoint, folder: RemotePath?, identityAgent: String?) throws {
        guard isSafe(endpoint.host), isSafe(endpoint.username) else {
            throw VaultError.remote("The host or user name contains characters that cannot be passed to ssh.")
        }
        var arguments = ["ssh"]
        if endpoint.port != 22 { arguments += ["-p", String(endpoint.port)] }
        if let identityAgent { arguments += ["-o", "IdentityAgent=\(identityAgent)"] }
        arguments.append("\(endpoint.username)@\(endpoint.host)")
        if let folder {
            let remote = "cd \(quote(folder.string)) 2>/dev/null; exec \"$SHELL\" -l"
            arguments += ["-t", remote]
        }
        let script = "#!/bin/sh\nrm -f \"$0\"\nclear\nexec " + arguments.map(quote).joined(separator: " ") + "\n"
        let folderURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Terminal", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let url = folderURL.appending(path: "\(endpoint.host)-\(UUID().uuidString.prefix(6)).command")
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        open(url)
    }

    static func openLocal(folder: URL) {
        open(folder)
    }

    private static func open(_ url: URL) {
        guard let app = TerminalApp.preferred.url else {
            NSWorkspace.shared.open(url)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    /// Single-quotes for /bin/sh.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func isSafe(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix("-")
            && value.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "._-:[]%".unicodeScalars.contains($0) }
    }
}
