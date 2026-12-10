import Testing
import VaultModels

struct FuzzyMatchTests {
    @Test func matchesSubsequences() {
        #expect(FuzzyMatch.score("prdweb", in: "production-web-1") != nil)
        #expect(FuzzyMatch.score("xyz", in: "production-web-1") == nil)
        #expect(FuzzyMatch.score("", in: "anything") == 0)
        #expect(FuzzyMatch.score("WEB", in: "production-web-1") != nil)
    }

    @Test func ranksPrefixesAndWordStartsHigher() throws {
        let prefix = try #require(FuzzyMatch.score("web", in: "web-1"))
        let wordStart = try #require(FuzzyMatch.score("web", in: "prod web-1"))
        let scattered = try #require(FuzzyMatch.score("web", in: "wide label"))
        #expect(prefix > wordStart)
        #expect(wordStart > scattered)
    }
}
