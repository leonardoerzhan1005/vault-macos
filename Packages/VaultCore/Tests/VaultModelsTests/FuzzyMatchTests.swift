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

struct NaturalKeyTests {
    func sorted(_ names: [String]) -> [String] {
        names.sorted { NaturalKey($0).compare(NaturalKey($1)) == .orderedAscending }
    }

    @Test func finderLikeOrder() {
        #expect(sorted(["file-10.txt", "file-2.txt", "File-1.txt"]) == ["File-1.txt", "file-2.txt", "file-10.txt"])
        #expect(sorted(["b", "Á", "a", "10", "9"]) == ["9", "10", "a", "Á", "b"])
        #expect(sorted(["img007", "img7", "img10"]).last == "img10")
        #expect(NaturalKey("same").compare(NaturalKey("same")) == .orderedSame)
    }
}
