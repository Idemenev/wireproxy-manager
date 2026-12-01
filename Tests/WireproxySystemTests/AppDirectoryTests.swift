import Foundation
import Testing
import TestSupport
import WireproxySystem

/// Каталог приложения (contracts/storage.md, R-14): каталог 0700, файлы 0600.
@Suite struct AppDirectoryTests {
    static func location(in temporary: TemporaryDirectory) -> URL {
        temporary.url.appendingPathComponent("Library/Application Support/WireproxyManager", isDirectory: true)
    }

    @Test func defaultLocationIsInApplicationSupportOfTheUser() {
        let expected = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/WireproxyManager").path
        #expect(AppDirectory.defaultURL().path == expected)
    }

    @Test func prepareCreatesTheDirectoryWithOwnerOnlyAccess() throws {
        let temporary = try TemporaryDirectory()
        let directory = AppDirectory(url: Self.location(in: temporary))

        try directory.prepare()

        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: directory.url.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
        #expect(try TemporaryDirectory.permissions(of: directory.url) == 0o700)
    }

    @Test func prepareRestrictsAnExistingDirectoryAndKeepsItsContent() throws {
        let temporary = try TemporaryDirectory()
        let directory = AppDirectory(url: Self.location(in: temporary))
        try FileManager.default.createDirectory(
            at: directory.url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let kept = directory.url.appendingPathComponent("instance.json")
        try Data("{}".utf8).write(to: kept)

        try directory.prepare()

        #expect(try TemporaryDirectory.permissions(of: directory.url) == 0o700)
        #expect(try Data(contentsOf: kept) == Data("{}".utf8))
    }

    @Test func prepareFailsWithTheSystemErrorCodeWhenTheLocationIsNotADirectory() throws {
        let temporary = try TemporaryDirectory()
        let blocker = temporary.url.appendingPathComponent("blocker")
        try Data().write(to: blocker)
        let directory = AppDirectory(url: blocker.appendingPathComponent("WireproxyManager", isDirectory: true))

        #expect(throws: AppDirectoryFailure(systemErrorCode: ENOTDIR)) {
            try directory.prepare()
        }
    }

    @Test func newFileIsCreatedWithOwnerOnlyAccess() throws {
        let temporary = try TemporaryDirectory()
        let directory = AppDirectory(url: Self.location(in: temporary))
        try directory.prepare()

        let descriptor = try directory.openFile(named: "instance.lock").get()
        close(descriptor)

        #expect(directory.lockFileURL == directory.url.appendingPathComponent("instance.lock"))
        #expect(try TemporaryDirectory.permissions(of: directory.lockFileURL) == 0o600)
        #expect(try Data(contentsOf: directory.lockFileURL).isEmpty)
    }

    @Test func existingFileIsRestrictedToOwnerOnlyAccessAndKeepsItsContent() throws {
        let temporary = try TemporaryDirectory()
        let directory = AppDirectory(url: Self.location(in: temporary))
        try directory.prepare()
        let file = directory.url.appendingPathComponent("instance.json")
        try Data("{\"state\":\"running\"}".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        let descriptor = try directory.openFile(named: "instance.json").get()
        close(descriptor)

        #expect(try TemporaryDirectory.permissions(of: file) == 0o600)
        #expect(try Data(contentsOf: file) == Data("{\"state\":\"running\"}".utf8))
    }

    @Test func openFileReportsTheSystemErrorCode() throws {
        let temporary = try TemporaryDirectory()
        let directory = AppDirectory(url: Self.location(in: temporary))

        // Каталог не создан: файл открыть нельзя, и каталог при этом не появляется.
        #expect(directory.openFile(named: "instance.lock") == .failure(AppDirectoryFailure(systemErrorCode: ENOENT)))
        #expect(!FileManager.default.fileExists(atPath: directory.url.path))
    }
}
