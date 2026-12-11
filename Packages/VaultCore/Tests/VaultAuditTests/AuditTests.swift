import Foundation
import Testing
@testable import VaultAudit

/// Output shaped like a real Ubuntu server with nginx, a Node app, Docker and certbot.
enum Fixture {
    static let output = """
    @@vault:system
    Linux 6.8.0-45-generic
    PRETTY_NAME="Ubuntu 24.04.1 LTS"
     10:22:01 up 41 days,  2:03,  1 user,  load average: 0.08, 0.05, 0.01
    @@vault:user
    1000
    @@vault:listeners
    LISTEN 0      511          0.0.0.0:80        0.0.0.0:*
    LISTEN 0      511          0.0.0.0:443       0.0.0.0:*
    LISTEN 0      4096         0.0.0.0:8080      0.0.0.0:*
    LISTEN 0      511        127.0.0.1:3000      0.0.0.0:*    users:(("node",pid=4321,fd=19))
    LISTEN 0      511        127.0.0.1:4000      0.0.0.0:*    users:(("python3",pid=5555,fd=3))
    LISTEN 0      128             [::]:22           [::]:*
    @@vault:processes
       1 init.scope       root     systemd
    4321 shop.service     deploy   node
    5555 session-3.scope  deploy   python3
    @@vault:nginx
    # configuration file /etc/nginx/nginx.conf:
    events {}
    http {
        include /etc/nginx/sites-enabled/*;
    # configuration file /etc/nginx/sites-enabled/shop:
        server {
            listen 443 ssl http2;
            server_name shop.example.com www.shop.example.com;
            ssl_certificate /etc/letsencrypt/live/shop.example.com/fullchain.pem;
            location / { proxy_pass http://127.0.0.1:3000; }  # node app
        }
        server {
            listen 80;
            server_name shop.example.com;
            return 301 https://$host$request_uri;
        }
    # configuration file /etc/nginx/sites-enabled/api:
        server {
            listen 80;
            server_name "api.example.com";
            location /v1/ { proxy_pass http://127.0.0.1:4000/; }
            location /old/ { proxy_pass http://127.0.0.1:4999; }
        }
        server {
            listen 80 default_server;
            server_name _;
            root /var/www/html;
        }
    }
    stream { server { listen 5432; proxy_pass db:5432; } }
    @@vault:apache
    @@vault:apacheFiles
    @@vault:caddy
    @@vault:proxyLabels
    @@vault:traefikFiles
    @@vault:addresses
    @@vault:docker
    web	nginx:alpine	running	Up 3 days	0.0.0.0:8080->80/tcp, :::8080->80/tcp	site
    worker	app:latest	running	Up 3 days		site
    old	redis:7	exited	Exited (0) 2 weeks ago
    @@vault:dockerRestart
    /web	unless-stopped
    /worker	no
    /old	always
    @@vault:unitsEnabled
    nginx.service                 enabled  enabled
    shop.service                  enabled  enabled
    docker.service                enabled  enabled
    certbot.timer                 enabled  enabled
    @@vault:unitsRunning
    nginx.service loaded active running A high performance web server
    shop.service  loaded active running Shop
    docker.service loaded active running Docker
    @@vault:timers
    Thu 2026-12-11 12:00:00 UTC 2h left Thu 2026-12-11 00:00:00 UTC 10h ago certbot.timer certbot.service
    @@vault:cron
    MAILTO=admin@example.com
    # m h dom mon dow command
    @reboot /home/deploy/start-bot.sh
    @@vault:fstab
    UUID=abc / ext4 defaults 0 1
    /dev/sdb1 /data ext4 defaults 0 2
    @@vault:mounts
    / /dev/sda1 ext4
    /data /dev/sdb1 ext4
    /mnt/backup //nas/backup cifs
    /var/lib/docker/overlay2/x overlay overlay
    @@vault:firewall
    ufw enabled
    firewalld missing
    netfilter-persistent missing
    nftables disabled
    iptables missing
    @@vault:certificates
    tool certbot
    """
}

struct AuditParsingTests {
    let report = AuditReport(output: Fixture.output)

    @Test func scriptIsSectionedAndSafe() {
        let sections = AuditScript.sections(Fixture.output)
        #expect(sections.count == AuditScript.Section.allCases.count)
        #expect(AuditScript.body.contains("sudo") == false)
        // Nothing in the script writes files or changes state.
        for forbidden in [" rm ", "> /", ">/etc", "systemctl start", "systemctl restart", "systemctl enable", "docker run", "apt ", "yum "] {
            #expect(!AuditScript.body.contains(forbidden), "\(forbidden)")
        }
        #expect(AuditScript.command.hasPrefix("echo ") && AuditScript.command.hasSuffix("| base64 -d | sh 2>&1; exit 0"))
    }

    @Test func parsesTheSystem() {
        #expect(report.system.contains("Ubuntu 24.04.1 LTS"))
        #expect(!report.isRoot)
    }

    @Test func parsesNginxServerBlocks() {
        let sites = report.sites
        #expect(sites.count == 4)   // the stream {} server is not a website
        let shop = sites[0]
        #expect(shop.names == ["shop.example.com", "www.shop.example.com"])
        #expect(shop.ports == [443] && shop.ssl)
        #expect(shop.proxyTargets == ["http://127.0.0.1:3000"])
        #expect(shop.configFile == "/etc/nginx/sites-enabled/shop")
        #expect(sites[2].names == ["api.example.com"] && sites[2].proxyTargets.count == 2)
        #expect(sites[3].names.isEmpty && sites[3].root == "/var/www/html")
    }

    @Test func parsesApacheVhosts() {
        let text = """
        VirtualHost configuration:
        *:443                  is a NameVirtualHost
                 default server example.com (/etc/apache2/sites-enabled/example-le-ssl.conf:2)
                 port 443 namevhost example.com (/etc/apache2/sites-enabled/example-le-ssl.conf:2)
                         alias www.example.com
        *:80                   blog.example.org (/etc/apache2/sites-enabled/blog.conf:1)
        ServerRoot: "/etc/apache2"
        """
        let sites = AuditParsers.apacheSites(text)
        #expect(sites.count == 2)
        #expect(sites[0].names == ["example.com", "www.example.com"] && sites[0].ssl && sites[0].ports == [443])
        #expect(sites[1].names == ["blog.example.org"] && sites[1].configFile == "/etc/apache2/sites-enabled/blog.conf")
    }

    @Test func parsesDockerPortsAndProcesses() {
        #expect(report.containers.count == 3)
        #expect(report.containers[0].hostPorts == [8080, 8080])
        #expect(report.containers[0].restartPolicy == "unless-stopped" && report.containers[0].composeProject == "site")
        #expect(!report.containers[2].isRunning)
        #expect(report.listeners.map(\.port) == [22, 80, 443, 3000, 4000, 8080])
        let node = report.listeners.first { $0.port == 3000 }
        #expect(node?.process == "node" && node?.pid == 4321 && node?.isLocalOnly == true)
        #expect(report.processes[4321]?.unit == "shop.service")
        let netstat = AuditParsers.listeners("tcp        0      0 0.0.0.0:22              0.0.0.0:*               LISTEN      812/sshd")
        #expect(netstat.first?.port == 22 && netstat.first?.pid == 812 && netstat.first?.process == "sshd")
        let denied = AuditParsers.containers("permission denied while trying to connect to the Docker daemon socket", restart: "")
        #expect(denied.containers.isEmpty && denied.error != nil)
    }

    @Test func parsesBootSettings() {
        #expect(report.isEnabled("nginx.service") == true)
        #expect(report.renewal.contains("systemd timer certbot.timer"))
        #expect(report.rebootCron == ["@reboot /home/deploy/start-bot.sh"])
        #expect(report.persistentFirewall == ["ufw"])
        #expect(report.mountsMissingFromFstab.map(\.target) == ["/mnt/backup"])
    }
}

struct AuditAnalysisTests {
    let report = AuditReport(output: Fixture.output)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func siteBehindASystemdServiceWithAFreshCertificateIsGreen() {
        let check = SiteCheck(url: "https://shop.example.com", httpStatus: 200, certificateExpiry: now.addingTimeInterval(80 * 86_400))
        let item = AuditAnalyzer.site(report.sites[0], in: report, check: check, now: now)
        #expect(item.status == .ok, "\(item.notes)")
        #expect(item.notes.contains { $0.text.contains("80 days left") })
        #expect(item.notes.contains { $0.text.contains("Renews automatically") })
    }

    @Test func handStartedBackendAndDeadPortAreFlagged() {
        let item = AuditAnalyzer.site(report.sites[2], in: report, check: nil, now: now)
        #expect(item.notes.contains { $0.status == .warning && $0.text.contains("started by hand") })
        #expect(item.notes.contains { $0.status == .problem && $0.text.contains("Nothing listens on port 4999") })
        #expect(item.status == .problem)
    }

    @Test func certificateDeadlines() {
        func status(daysLeft: Double, renewal: Bool) -> AuditStatus {
            var output = Fixture.output
            if !renewal {
                output = output.replacingOccurrences(of: "certbot.timer", with: "other.timer")
            }
            let report = AuditReport(output: output)
            let check = SiteCheck(url: "https://x", httpStatus: 200, certificateExpiry: now.addingTimeInterval(daysLeft * 86_400))
            return AuditAnalyzer.overall(AuditAnalyzer.certificateNotes(check, report: report, now: now))
        }
        #expect(status(daysLeft: 90, renewal: true) == .ok)
        #expect(status(daysLeft: 20, renewal: true) == .warning)
        #expect(status(daysLeft: 3, renewal: true) == .problem)
        #expect(status(daysLeft: -2, renewal: true) == .problem)
        #expect(status(daysLeft: 90, renewal: false) == .warning)
        #expect(status(daysLeft: 20, renewal: false) == .problem)
    }

    @Test func containersAndReboot() {
        let items = report.containers.map { AuditAnalyzer.container($0, in: report) }
        #expect(items.map(\.status) == [.ok, .warning, .problem])
        let boot = AuditAnalyzer.bootChecks(report)
        #expect(boot.first { $0.id == "boot|firewall" }?.status == .ok)
        #expect(boot.first { $0.id == "boot|mounts" }?.status == .warning)
        #expect(boot.contains { $0.id == "boot|cron" })
        #expect(boot.contains { $0.id == "boot|root" })
    }

    @Test func responseStatusLine() {
        #expect(SiteProbe.status(fromResponse: Data("HTTP/1.1 301 Moved Permanently\r\n".utf8)) == 301)
        #expect(SiteProbe.status(fromResponse: Data("SSH-2.0-OpenSSH".utf8)) == nil)
    }
}
