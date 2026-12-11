import Foundation

/// What the background-monitoring key runs on a server. Installed once as
/// ~/.vault/monitor.sh; the key's authorized_keys line forces exactly that script
/// (`restrict,command=…`), so the key can't open a shell, forward ports or run anything else.
public enum MonitorScript {
    public static let keyComment = "vault-monitor"
    static let statsMarker = "@@@@vault-stats"

    /// The audit script, then the load script, separated by a marker.
    public static var script: String {
        "#!/bin/sh\n# Vault background check (read-only). Installed by Vault; safe to delete.\n"
            + AuditScript.body + "\necho \"\(statsMarker)\"\n" + ServerStats.body + "\nexit 0\n"
    }

    /// The authorized_keys line for the monitoring public key.
    public static func authorizedKeysLine(publicKey: String) -> String {
        #"restrict,command="sh \"$HOME/.vault/monitor.sh\"" "# + publicKey + " " + keyComment
    }

    /// Run once over a normal (Touch ID) session: writes the script and appends the key
    /// line unless it's already there. Never rewrites authorized_keys.
    public static func installCommand(publicKey: String) -> String {
        let script = Data(self.script.utf8).base64EncodedString()
        let line = Data(authorizedKeysLine(publicKey: publicKey).utf8).base64EncodedString()
        let blob = publicKey.split(separator: " ").dropFirst().first.map(String.init) ?? publicKey
        let body = """
        set -e
        umask 077
        mkdir -p "$HOME/.vault" "$HOME/.ssh"
        echo \(script) | base64 -d > "$HOME/.vault/monitor.sh"
        chmod 700 "$HOME/.vault/monitor.sh"
        touch "$HOME/.ssh/authorized_keys"
        if ! grep -qF "\(blob)" "$HOME/.ssh/authorized_keys"; then
          [ -s "$HOME/.ssh/authorized_keys" ] && [ -n "$(tail -c 1 "$HOME/.ssh/authorized_keys")" ] && echo >> "$HOME/.ssh/authorized_keys"
          echo \(line) | base64 -d >> "$HOME/.ssh/authorized_keys"
          echo >> "$HOME/.ssh/authorized_keys"
        fi
        echo VAULT-MONITOR-INSTALLED
        """
        return "echo \(Data(body.utf8).base64EncodedString()) | base64 -d | sh 2>&1; exit 0"
    }

    /// Removes the key line and the script.
    public static func uninstallCommand(publicKey: String) -> String {
        let blob = publicKey.split(separator: " ").dropFirst().first.map(String.init) ?? publicKey
        let body = """
        if [ -f "$HOME/.ssh/authorized_keys" ]; then
          grep -vF "\(blob)" "$HOME/.ssh/authorized_keys" > "$HOME/.ssh/authorized_keys.vault-new" || true
          [ -f "$HOME/.ssh/authorized_keys.vault-new" ] && cat "$HOME/.ssh/authorized_keys.vault-new" > "$HOME/.ssh/authorized_keys" && rm -f "$HOME/.ssh/authorized_keys.vault-new"
        fi
        rm -f "$HOME/.vault/monitor.sh"
        echo VAULT-MONITOR-REMOVED
        """
        return "echo \(Data(body.utf8).base64EncodedString()) | base64 -d | sh 2>&1; exit 0"
    }

    /// Splits the forced script's output into the audit report and the load sample.
    public static func parse(_ output: String, date: Date = Date()) -> (report: AuditReport, stats: ServerStats?) {
        let parts = output.components(separatedBy: "\n\(statsMarker)\n")
        let report = AuditReport(output: parts[0])
        let stats = parts.count > 1 ? ServerStats(output: parts[1], date: date) : nil
        return (report, stats)
    }

    /// Problems worth an alert, keyed so the same problem isn't reported twice: stopped
    /// containers, dead site backends, the web server not running.
    public static func problems(in report: AuditReport) -> [String: String] {
        var result: [String: String] = [:]
        for site in report.sites {
            let item = AuditAnalyzer.site(site, in: report, check: nil)
            for note in item.notes where note.status == .problem {
                result["site|\(item.title)|\(note.text)"] = "\(item.title): \(note.text)"
            }
        }
        for container in report.containers {
            let item = AuditAnalyzer.container(container, in: report)
            if item.status == .problem, container.restartsAtBoot || container.composeProject != nil {
                result["container|\(container.name)"] = "Container “\(container.name)” is down: \(container.statusText)"
            }
        }
        return result
    }
}
