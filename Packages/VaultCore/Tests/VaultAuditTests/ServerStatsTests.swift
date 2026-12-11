import Foundation
import Testing
@testable import VaultAudit

struct ServerStatsTests {
    let output = """
    @@load
    3.20 2.10 1.50 2/345 6789
    @@cores
    4
    @@stat1
    cpu  1000 0 500 8000 100 0 0 0 0 0
    @@stat2
    cpu  1300 0 600 8050 150 0 0 0 0 0
    @@mem
    MemTotal:        8000000 kB
    MemFree:          500000 kB
    MemAvailable:    2000000 kB
    Buffers:          100000 kB
    Cached:          1000000 kB
    SwapTotal:       2000000 kB
    SwapFree:        1500000 kB
    @@uptime
    3628800.12 1000.00
    @@df
    Filesystem     1024-blocks      Used Available Capacity Mounted on
    /dev/sda1         51474912  47000000   4474912      92% /
    /dev/sdb1        103081248  20000000  83081248      20% /data
    /dev/loop0           65536     65536         0     100% /snap/core/1
    @@ps
     4321 mysql     45.2 20.1 mysqld
      812 www-data  12.0  1.5 php-fpm8.2
    """

    @Test func parsesTheSample() {
        let stats = ServerStats(output: output)
        #expect(stats.cores == 4 && stats.load1 == 3.2 && stats.load15 == 1.5)
        // deltas: user 300, system 100, idle 50, iowait 50 → busy 400 of 500
        #expect(abs((stats.cpu ?? 0) - 0.8) < 0.001)
        #expect(abs((stats.ioWait ?? 0) - 0.1) < 0.001)
        #expect(abs(stats.memoryUsedFraction - 0.75) < 0.001)
        #expect(abs(stats.swapUsedFraction - 0.25) < 0.001)
        #expect(stats.disks.map(\.mount) == ["/", "/data"])
        #expect(stats.fullestDisk?.mount == "/")
        #expect(ServerStats.diskStatus(stats.disks[0]) == .problem)
        #expect(stats.processes.first?.command == "mysqld" && stats.processes.first?.cpu == 45.2)
        #expect(Int(stats.uptimeSeconds ?? 0) == 3_628_800)
        #expect(stats.cpuStatus == .warning && stats.loadStatus == .ok && stats.overallStatus == .problem)
    }

    @Test func scriptOnlyReads() {
        for forbidden in [" rm ", "> /", "sudo", "kill"] {
            #expect(!ServerStats.body.contains(forbidden), "\(forbidden)")
        }
        #expect(ServerStats.command.hasSuffix("| base64 -d | sh 2>&1; exit 0"))
    }
}

struct MonitorScriptTests {
    @Test func keyLineIsRestrictedToTheScript() {
        let line = MonitorScript.authorizedKeysLine(publicKey: "ssh-ed25519 AAAAC3Nza")
        #expect(line.hasPrefix(#"restrict,command="sh \"$HOME/.vault/monitor.sh\"" ssh-ed25519 AAAAC3Nza vault-monitor"#))
    }

    @Test func installNeverRewritesAuthorizedKeys() throws {
        let command = MonitorScript.installCommand(publicKey: "ssh-ed25519 AAAAC3Nza")
        let encoded = try #require(command.split(separator: " ").dropFirst().first)
        let body = String(decoding: try #require(Data(base64Encoded: String(encoded))), as: UTF8.self)
        #expect(body.contains("f=\"$HOME/.ssh/authorized_keys\"") && body.contains(">> \"$f\""))
        // Only appends: no single ">" into the file anywhere.
        #expect(body.range(of: #"(^|[^>])> "\$f""#, options: .regularExpression) == nil)
        #expect(body.contains("grep -qF \"AAAAC3Nza\""))
    }

    @Test func uninstallChecksBeforeReplacing() throws {
        #expect(MonitorScript.uninstallCommand(publicKey: "ssh-ed25519 short") == nil)
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHk8ZQ2vYv3qG1x5o0T3b7d"
        let command = try #require(MonitorScript.uninstallCommand(publicKey: key))
        let encoded = try #require(command.split(separator: " ").dropFirst().first)
        let body = String(decoding: try #require(Data(base64Encoded: String(encoded))), as: UTF8.self)
        #expect(body.contains("vault-bak") && body.contains("$((before - removed))"))
    }

    @Test func scriptStaysReadOnlyAndSplits() {
        for forbidden in [" rm ", "sudo", "systemctl restart", "docker run"] {
            #expect(!MonitorScript.script.contains(forbidden), "\(forbidden)")
        }
        let output = Fixture.output + "\n@@@@vault-stats\n@@load\n0.5 0.4 0.3 1/2 3\n@@cores\n2\n"
        let (report, stats) = MonitorScript.parse(output)
        #expect(!report.sites.isEmpty)
        #expect(stats?.cores == 2)
        #expect(report.certificateTools == ["tool certbot"])
    }

    @Test func problemsAreKeyedAndSkipOldStoppedContainers() {
        let report = AuditReport(output: Fixture.output)
        let problems = MonitorScript.problems(in: report)
        // api.example.com's backend on 4999 is dead; "old" redis exited weeks ago but has restart: always.
        #expect(problems.values.contains { $0.contains("4999") })
        #expect(problems.keys.contains("container|old"))
    }
}
