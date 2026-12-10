import Foundation
import Testing
@testable import VaultModels

struct BrowsingTests {
    @Test func uniqueNames() {
        #expect(UniqueName.copy(of: "report.pdf", existing: []) == "report copy.pdf")
        #expect(UniqueName.copy(of: "report.pdf", existing: ["report copy.pdf"]) == "report copy 2.pdf")
        #expect(UniqueName.copy(of: ".bashrc", existing: []) == ".bashrc copy")
        #expect(UniqueName.copy(of: "Makefile", existing: []) == "Makefile copy")
        #expect(UniqueName.fresh("untitled folder", existing: ["untitled folder", "untitled folder 2"]) == "untitled folder 3")
        #expect(UniqueName.isValid("a.txt"))
        #expect(!UniqueName.isValid("a/b"))
        #expect(!UniqueName.isValid(".."))
    }

    @Test func history() {
        var history = BrowserHistory()
        let a = RemotePath("/a"), b = RemotePath("/b"), c = RemotePath("/c")
        history.visit(from: a, to: b)
        history.visit(from: b, to: c)
        #expect(history.goBack(from: c) == b)
        #expect(history.goBack(from: b) == a)
        #expect(!history.canGoBack)
        #expect(history.goForward(from: a) == b)
        history.visit(from: b, to: a)
        #expect(!history.canGoForward)
    }

    @Test func sortingKeepsFoldersFirst() {
        let items = [
            RemoteItem(path: RemotePath("/b.txt"), kind: .file, size: 10),
            RemoteItem(path: RemotePath("/A"), kind: .directory),
            RemoteItem(path: RemotePath("/a.txt"), kind: .file, size: 99),
            RemoteItem(path: RemotePath("/.hidden"), kind: .file),
        ]
        let byName = FileListing.prepare(items, sort: FileSort(), filter: "", showHidden: false)
        #expect(byName.map(\.name) == ["A", "a.txt", "b.txt"])
        let bySizeDesc = FileListing.prepare(items, sort: FileSort(column: .size, ascending: false), filter: "", showHidden: true)
        #expect(bySizeDesc.map(\.name) == ["A", "a.txt", "b.txt", ".hidden"])
        let filtered = FileListing.prepare(items, sort: FileSort(), filter: "B.T", showHidden: false)
        #expect(filtered.map(\.name) == ["b.txt"])
    }
}
