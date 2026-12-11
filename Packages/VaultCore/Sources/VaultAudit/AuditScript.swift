import Foundation

/// The fixed, read-only shell script behind "Server Audit". It only reads configuration
/// and status (no sudo, no writes, no package installs) and prints sections marked with
/// "@@vault:<name>". Nothing from the user or the server is ever interpolated into it.
public enum AuditScript {
    public static let marker = "@@vault:"

    /// Sections in the order they are printed.
    public enum Section: String, CaseIterable, Sendable {
        case system, user, listeners, processes, nginx, apache, docker, dockerRestart
        case unitsEnabled, unitsRunning, timers, cron, fstab, mounts, firewall, certificates
    }

    static let body = #"""
    T=""; command -v timeout >/dev/null 2>&1 && T="timeout 10"
    S() { echo "@@vault:$1"; }
    S system; uname -sr; grep '^PRETTY_NAME=' /etc/os-release 2>/dev/null; uptime
    S user; id -u
    S listeners; $T ss -tlnpH 2>/dev/null || $T netstat -tlnp 2>/dev/null
    S processes; { $T ps -eo pid=,unit=,user=,comm= 2>/dev/null || $T ps -eo pid=,user=,comm=; } | head -c 1000000
    S nginx
    if command -v nginx >/dev/null 2>&1 || [ -d /etc/nginx ]; then
      { $T nginx -T 2>/dev/null || for f in /etc/nginx/nginx.conf /etc/nginx/conf.d/*.conf /etc/nginx/sites-enabled/*; do
        [ -r "$f" ] && { echo "# configuration file $f:"; $T cat "$f"; echo; }
      done; } | head -c 4000000
    fi
    S apache
    for c in apache2ctl apachectl httpd; do
      if command -v $c >/dev/null 2>&1; then $T $c -S 2>&1 | head -c 500000; break; fi
    done
    S docker
    if command -v docker >/dev/null 2>&1; then
      $T docker ps -a --no-trunc --format '{{.Names}}	{{.Image}}	{{.State}}	{{.Status}}	{{.Ports}}	{{.Label "com.docker.compose.project"}}' 2>&1 | head -c 1000000
    fi
    S dockerRestart
    if command -v docker >/dev/null 2>&1; then
      ids=$($T docker ps -aq 2>/dev/null)
      [ -n "$ids" ] && $T docker inspect --format '{{.Name}}	{{.HostConfig.RestartPolicy.Name}}' $ids 2>/dev/null
    fi
    S unitsEnabled; $T systemctl list-unit-files --type=service,timer,socket --no-legend --no-pager 2>/dev/null
    S unitsRunning; $T systemctl list-units --type=service --state=running --no-legend --no-pager --plain 2>/dev/null
    S timers; $T systemctl list-timers --all --no-legend --no-pager 2>/dev/null
    S cron; $T crontab -l 2>/dev/null; $T cat /etc/crontab /etc/cron.d/* 2>/dev/null | head -c 200000
    S fstab; $T cat /etc/fstab 2>/dev/null
    S mounts; $T findmnt -rn -o TARGET,SOURCE,FSTYPE 2>/dev/null || $T cat /proc/mounts
    S firewall
    for u in ufw firewalld netfilter-persistent nftables iptables; do
      printf '%s ' "$u"; $T systemctl is-enabled "$u" 2>/dev/null || echo missing
    done
    for f in /etc/iptables/rules.v4 /etc/sysconfig/iptables /etc/nftables.conf; do [ -s "$f" ] && echo "file $f"; done
    S certificates
    command -v certbot >/dev/null 2>&1 && echo "tool certbot"
    [ -d "$HOME/.acme.sh" ] && echo "tool acme.sh"
    command -v lego >/dev/null 2>&1 && echo "tool lego"
    ls -1 /etc/letsencrypt/live 2>/dev/null | sed 's/^/live /'
    """#

    /// One command for any login shell (bash, zsh, fish): the script travels base64-encoded,
    /// runs in /bin/sh with stderr folded in, and always exits 0.
    public static var command: String {
        let encoded = Data(body.utf8).base64EncodedString()
        return "echo \(encoded) | base64 -d | sh 2>&1; exit 0"
    }

    /// Splits the output into sections (missing sections are empty).
    public static func sections(_ output: String) -> [Section: String] {
        var result: [Section: String] = [:]
        var current: Section?
        var lines: [Substring] = []
        func flush() {
            if let current { result[current] = lines.joined(separator: "\n") }
            lines = []
        }
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix(marker), let section = Section(rawValue: String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)) {
                flush()
                current = section
            } else if current != nil {
                lines.append(line)
            }
        }
        flush()
        return result
    }
}
