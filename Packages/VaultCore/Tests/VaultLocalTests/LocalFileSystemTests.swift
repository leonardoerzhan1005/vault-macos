import Darwin
import Foundation
import Testing
import VaultModels
@testable import VaultLocal

struct LocalFileSystemTests {
    func makeDir() throws -> RemotePath {
        let url = FileManager.default.temporaryDirectory.appending(path: "vault-local-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return RemotePath(url.resolvingSymlinksInPath().path)
    }

    @Test func listsWithMetadata() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(atPath: dir.string) }
        try Data("hello".utf8).write(to: URL(fileURLWithPath: dir.appending("a.txt").string))
        try FileManager.default.createDirectory(atPath: dir.appending("sub").string, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(atPath: dir.appending("link").string, withDestinationPath: dir.appending("sub").string)

        let fs = LocalFileSystem()
        let items = try await fs.list(dir).sorted { $0.name < $1.name }
        #expect(items.map(\.name) == ["a.txt", "link", "sub"])
        #expect(items[0].kind == .file && items[0].size == 5)
        #expect(items[1].kind == .symlink && items[1].linkTargetKind == .directory && items[1].isDirectoryLike)
        #expect(items[2].kind == .directory)
        #expect(items[0].owner?.isEmpty == false)
        #expect(items[0].modified != nil)
    }

    @Test func operations() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(atPath: dir.string) }
        let fs = LocalFileSystem()
        let folder = dir.appending("new")
        try await fs.mkdir(folder)
        await #expect(throws: (any Error).self) { try await fs.mkdir(folder) }

        let file = folder.appending("f.bin")
        try Data(repeating: 7, count: 3_000_000).write(to: URL(fileURLWithPath: file.string))
        try await fs.chmod(file, mode: FilePermissions(rawValue: 0o600))
        #expect(try await fs.stat(file).permissions?.octal == "600")

        try await fs.rename(file, to: folder.appending("g.bin"))
        await #expect(throws: VaultError.noSuchFile(file.string)) { try await fs.stat(file) }

        // Resume a copy from an offset.
        let target = URL(fileURLWithPath: dir.appending("copy.bin").string)
        try Data(repeating: 7, count: 1000).write(to: target)
        try await fs.download(folder.appending("g.bin"), to: target, offset: 1000, progress: { _ in })
        #expect(try Data(contentsOf: target) == Data(repeating: 7, count: 3_000_000))

        await #expect(throws: (any Error).self) { try await fs.delete(folder, recursive: false) }
        try await fs.delete(folder, recursive: true)
        #expect(!FileManager.default.fileExists(atPath: folder.string))
    }

    @Test func listingTenThousandFilesIsFast() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(atPath: dir.string) }
        for i in 0..<10_000 {
            // POSIX create: much faster than FileManager when the Mac is busy.
            let fd = Darwin.open(dir.appending("file-\(i).txt").string, O_CREAT | O_WRONLY, 0o644)
            if fd >= 0 { Darwin.close(fd) }
        }
        let clock = ContinuousClock()
        let fs = LocalFileSystem()
        var items: [RemoteItem] = []
        let elapsed = try await clock.measure { items = try await fs.list(dir) }
        #expect(items.count == 10_000)
        var prepared: [RemoteItem] = []
        let sorting = clock.measure {
            prepared = FileListing.prepare(items, sort: FileSort(column: .name), filter: "", showHidden: false)
        }
        #expect(sorting < .seconds(1), "sorting took \(sorting)")
        #expect(prepared.first?.name == "file-0.txt")
        #expect(prepared[1].name == "file-1.txt")
        #expect(prepared[2].name == "file-2.txt")   // natural sort, not file-10
        #expect(elapsed < .seconds(2), "listing took \(elapsed)")
    }
}
