import Foundation
import Testing
import VaultModels
@testable import VaultImport

struct SSHConfigParserTests {
    let sample = """
    # Global defaults
    ServerAliveInterval 30

    Host web-prod web-prod-2
        HostName 10.0.0.5
        User deploy
        Port 2222
        IdentityFile ~/.ssh/id_ed25519
        IdentityFile "~/.ssh/my key"

    Host db
      HostName=db.internal   # trailing comment
      ProxyJump bastion

    Host bastion
      HostName bastion.example.com
      IdentitiesOnly yes

    Match host *.corp
      User corp

    Host *.example.com !secret.example.com
      User example

    Host *
      User fallback
      Port 22

    Include ~/.ssh/config.d/*
    """

    @Test func parsesBlocksAndIncludes() {
        let config = SSHConfigParser.parse(sample)
        #expect(config.blocks.count == 5)
        #expect(config.blocks[0].patterns == ["web-prod", "web-prod-2"])
        #expect(config.includes == ["~/.ssh/config.d/*"])
        #expect(config.global.first?.key == "serveraliveinterval")
        #expect(config.warnings.contains { $0.contains("Match") })
        #expect(config.concreteAliases == ["web-prod", "web-prod-2", "db", "bastion"])
    }

    @Test func resolvesWithFirstValueWins() {
        let config = SSHConfigParser.parse(sample)
        let web = config.resolve("web-prod")
        #expect(web.hostName == "10.0.0.5")
        #expect(web.user == "deploy")
        #expect(web.port == 2222)
        #expect(web.identityFiles == ["~/.ssh/id_ed25519", "~/.ssh/my key"])

        let db = config.resolve("db")
        #expect(db.hostName == "db.internal")
        #expect(db.user == "fallback")
        #expect(db.proxyJump == "bastion")
        #expect(db.port == 22)
    }

    @Test func negatedPatterns() {
        #expect(SSHConfigParser.matches("a.example.com", patterns: ["*.example.com", "!secret.example.com"]))
        #expect(!SSHConfigParser.matches("secret.example.com", patterns: ["*.example.com", "!secret.example.com"]))
        #expect(SSHConfigParser.glob("web-?", "web-1"))
        #expect(!SSHConfigParser.glob("web-?", "web-10"))
        #expect(SSHConfigParser.glob("*", "anything"))
        #expect(SSHConfigParser.glob("WEB*", "web-prod"))
    }

    @Test func keywordSyntaxVariants() {
        #expect(SSHConfigParser.splitKeyword("Port 22")! == ("port", "22"))
        #expect(SSHConfigParser.splitKeyword("Port=22")! == ("port", "22"))
        #expect(SSHConfigParser.splitKeyword("Port = 22")! == ("port", "22"))
        #expect(SSHConfigParser.splitKeyword("User   bob  # me")! == ("user", "bob"))
        #expect(SSHConfigParser.splitKeyword("Lonely") == nil)
    }

    @Test func importerDrafts() {
        let config = SSHConfigParser.parse(sample)
        let drafts = SSHConfigImporter.drafts(from: config, defaultUser: "me")
        #expect(drafts.map(\.alias) == ["web-prod", "web-prod-2", "db", "bastion"])
        let web = drafts[0]
        #expect(web.authType == .key)
        #expect(web.port == 2222)
        let db = drafts[2]
        #expect(db.authType == .agent)
        #expect(db.proxyJump == "bastion")
        let bastion = drafts[3]
        #expect(bastion.authType == .password)
        #expect(bastion.username == "fallback")
    }
}
