import Foundation
import Testing
@testable import VaultAudit

struct ProxyParsingTests {
    @Test func parsesCaddyfileSites() {
        let text = """
        # configuration file /etc/caddy/Caddyfile:
        {
            email admin@example.com
        }
        (common) {
            encode gzip
        }
        shop.example.com, www.shop.example.com {
            import common
            reverse_proxy localhost:3000
        }
        http://blog.example.com {
            root * /var/www/blog   # static
            file_server
        }
        api.example.com {
            handle /v1/* {
                reverse_proxy app:8080
            }
            php_fastcgi unix//run/php/php-fpm.sock
        }
        :8081 {
            respond "ok"
        }
        """
        let sites = AuditParsers.caddySites(text)
        #expect(sites.count == 4)
        #expect(sites[0].names == ["shop.example.com", "www.shop.example.com"])
        #expect(sites[0].ssl && sites[0].ports == [443])
        #expect(sites[0].proxyTargets == ["localhost:3000"])
        #expect(sites[0].server == .caddy)
        #expect(sites[1].names == ["blog.example.com"] && !sites[1].ssl && sites[1].ports == [80])
        #expect(sites[1].root == "/var/www/blog")
        #expect(sites[2].proxyTargets == ["app:8080", "unix//run/php/php-fpm.sock"])
        #expect(sites[3].names.isEmpty && sites[3].ports == [8081] && !sites[3].ssl)
    }

    @Test func parsesBracelessCaddyfile() {
        let sites = AuditParsers.caddySites("# configuration file /etc/caddy/Caddyfile:\nexample.com\nreverse_proxy 127.0.0.1:9000\n")
        #expect(sites.count == 1)
        #expect(sites.first?.names == ["example.com"])
        #expect(sites.first?.proxyTargets == ["127.0.0.1:9000"])
    }

    @Test func parsesTraefikAndCaddyLabels() {
        let text = """
        /shop-app-1\ttraefik.http.routers.shop.rule=Host(`shop.example.com`) || Host(`www.shop.example.com`)
        /shop-app-1\ttraefik.http.routers.shop.entrypoints=websecure
        /shop-app-1\ttraefik.http.routers.shop.tls.certresolver=le
        /shop-app-1\ttraefik.http.routers.shop-http.rule=Host(`shop.example.com`) || Host(`www.shop.example.com`)
        /shop-app-1\ttraefik.http.routers.shop-http.entrypoints=web
        /shop-app-1\ttraefik.http.services.shop.loadbalancer.server.port=3000
        /wiki\tcaddy=wiki.example.com
        /wiki\tcaddy.reverse_proxy={{upstreams 80}}
        /regex\ttraefik.http.routers.r.rule=HostRegexp(`{sub:[a-z]+}.example.com`)
        """
        let sites = AuditParsers.labelSites(text)
        #expect(sites.count == 2)
        #expect(sites[0].server == .traefik)
        #expect(sites[0].names == ["shop.example.com", "www.shop.example.com"])
        #expect(sites[0].ports == [80, 443] && sites[0].ssl)
        #expect(sites[0].proxyTargets == ["container:shop-app-1:3000"])
        #expect(sites[1].server == .caddy && sites[1].names == ["wiki.example.com"] && sites[1].ssl)
    }

    @Test func hostRules() {
        #expect(AuditParsers.hostsInRule("Host(`a.com`, `b.com`) && PathPrefix(`/x`)") == ["a.com", "b.com"])
        #expect(AuditParsers.hostsInRule("HostRegexp(`.+`)").isEmpty)
        #expect(AuditParsers.traefikFileSites("      rule: \"Host(`files.example.com`)\"").first?.names == ["files.example.com"])
    }

    @Test func serverAddresses() {
        let addresses = AuditParsers.addresses("127.0.0.1\n203.0.113.7\n::1\nfe80::1\n2001:db8::7\n10.0.0.5 172.17.0.1 ")
        #expect(addresses == ["203.0.113.7", "2001:db8::7", "10.0.0.5", "172.17.0.1"])
    }
}

struct ProxyAnalysisTests {
    @Test func dockerBackendsAndProxyContainer() throws {
        var output = Fixture.output.replacingOccurrences(of: "@@vault:dockerRestart\n", with: "@@vault:dockerRestart\n/caddy\tunless-stopped\n")
        output = output.replacingOccurrences(of: "@@vault:docker\n", with: "@@vault:docker\ncaddy\tcaddy:2\trunning\tUp 1 day\t0.0.0.0:443->443/tcp\t\n")
        output += "\n@@vault:caddy\n# configuration file docker:caddy:/etc/caddy/Caddyfile:\nwiki.example.com {\n reverse_proxy web:80\n}\n"
        let report = AuditReport(output: output)
        let site = try #require(report.sites.first { $0.server == .caddy })
        let item = AuditAnalyzer.site(site, in: report, check: nil)
        #expect(item.notes.contains { $0.text.contains("Caddy (container “caddy”)") && $0.status == .ok })
        #expect(item.notes.contains { $0.text.contains("Backend “web” is container “web”") && $0.status == .ok })
        #expect(item.status == .ok)
    }

    @Test func dnsPointsHereElsewhereOrCloudflare() {
        var report = AuditReport(output: Fixture.output + "\n@@vault:addresses\n203.0.113.7\n10.0.0.5\n")
        #expect(report.addresses == ["203.0.113.7", "10.0.0.5"])
        var check = SiteCheck(url: "https://shop.example.com", httpStatus: 200)
        check.addresses = ["203.0.113.7"]
        #expect(AuditAnalyzer.dnsNotes(check, report: report).first?.status == .ok)
        check.addresses = ["198.51.100.1"]
        #expect(AuditAnalyzer.dnsNotes(check, report: report).first?.status == .warning)
        check.serverHeader = "cloudflare"
        #expect(AuditAnalyzer.dnsNotes(check, report: report).first?.status == .unknown)
        report.addresses.insert("198.51.100.1")
        #expect(AuditAnalyzer.dnsNotes(check, report: report).first?.status == .ok)
    }

    @Test func serverHeader() {
        let data = Data("HTTP/1.1 200 OK\r\nDate: x\r\nServer: cloudflare\r\n\r\nbody".utf8)
        #expect(SiteProbe.header("server", in: data) == "cloudflare")
        #expect(SiteProbe.header("x-none", in: data) == nil)
    }
}

struct ContainerNginxTests {
    static let output: String = {
        var output = Fixture.output
        output = output.replacingOccurrences(of: "@@vault:docker\n", with: """
            @@vault:docker
            proxy\tnginx:1.27\trunning\tUp 2 days\t0.0.0.0:80->80/tcp, 0.0.0.0:443->443/tcp\tsozz
            sozz-app-1\tsozz/app\trunning\tUp 2 days\t\tsozz
            gateway\tnginxproxy/nginx-proxy\trunning\tUp 2 days\t0.0.0.0:8443->443/tcp\t
            blog\twordpress\trunning\tUp 2 days\t\t

            """)
        output = output.replacingOccurrences(of: "@@vault:dockerRestart\n", with: """
            @@vault:dockerRestart
            /proxy\talways
            /sozz-app-1\tunless-stopped
            /gateway\talways
            /blog\tno

            """)
        // What the script prints for `docker exec proxy nginx -T` (markers rewritten by sed).
        output += """

            @@vault:nginx
            # configuration file docker:proxy:/etc/nginx/nginx.conf:
            http { include /etc/nginx/conf.d/*.conf;
            # configuration file docker:proxy:/etc/nginx/conf.d/sozz.conf:
            server {
                listen 443 ssl;
                server_name sozz.kz www.sozz.kz;
                ssl_certificate /etc/ssl/sozz.pem;
                location / { proxy_pass http://app:3000; }
            }
            }
            # configuration file docker:gateway:/etc/nginx/conf.d/default.conf:
            http {
            upstream blog.kz { server 172.18.0.5:80; }
            server { listen 443 ssl; server_name blog.kz; location / { proxy_pass http://blog.kz; } }
            }
            @@vault:proxyLabels
            /blog\tenv:VIRTUAL_HOST=blog.kz
            /blog\tenv:LETSENCRYPT_HOST=blog.kz
            """
        return output
    }()

    @Test func nginxInsideAContainer() throws {
        let report = AuditReport(output: Self.output)
        let site = try #require(report.sites.first { $0.names.contains("sozz.kz") })
        #expect(site.server == .nginx && site.ssl && site.ports == [443])
        #expect(site.configFile == "docker:proxy:/etc/nginx/conf.d/sozz.conf")
        let item = AuditAnalyzer.site(site, in: report, check: nil)
        #expect(item.notes.contains { $0.text.hasPrefix("nginx (container “proxy”)") && $0.status == .ok })
        #expect(item.notes.contains { $0.text.contains("Backend “app” is container “sozz-app-1”") && $0.status == .ok })
        #expect(!item.notes.contains { $0.text.contains("nginx.service") })
    }

    @Test func nginxProxyVirtualHost() throws {
        let report = AuditReport(output: Self.output)
        let blogs = report.sites.filter { $0.names.contains("blog.kz") }
        #expect(blogs.count == 1)
        let site = try #require(blogs.first)
        #expect(site.configFile == "label:blog" && site.ssl)
        let item = AuditAnalyzer.site(site, in: report, check: nil)
        #expect(item.notes.contains { $0.text.hasPrefix("nginx (container “gateway”)") })
        #expect(item.notes.contains { $0.text.contains("container “blog”") && $0.status == .warning })
    }
}
