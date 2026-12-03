import Darwin
import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Защита хранилища логов (FR-036, R-14; data-model.md `LogStoreState`;
/// сценарии 17, 32, 33 истории 3). Только временный каталог и искусственные
/// записи; списки доступа задаются системной командой `chmod +a`.
@Suite(.serialized) struct StorageProtectionTests {
    final class Stand {
        let temporary: TemporaryDirectory
        let logs: URL

        init() throws {
            temporary = try TemporaryDirectory(prefix: "wpm-logs")
            logs = temporary.url.appendingPathComponent("Logs", isDirectory: true)
        }

        deinit {
            // Снять флаг неизменяемости, если тест его ставил: иначе каталог не удалить.
            _ = chflags(logs.path, 0)
        }

        func segment(_ number: Int) -> URL { logs.appendingPathComponent("log-\(number).jsonl") }
    }

    static func mode(_ url: URL) -> mode_t {
        var status = stat()
        return lstat(url.path, &status) == 0 ? status.st_mode & 0o7777 : 0
    }

    static func hasACL(_ url: URL) -> Bool {
        guard let list = acl_get_link_np(url.path, ACL_TYPE_EXTENDED) else { return false }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        var entry: acl_entry_t?
        return acl_get_entry(list, ACL_FIRST_ENTRY.rawValue, &entry) == 0
    }

    /// Разрешающий список доступа другим пользователям системы.
    static func allowEveryone(_ url: URL, inherited: Bool = false) throws {
        let rule = inherited ? "everyone allow read,write,file_inherit,directory_inherit" : "everyone allow read,write"
        let process = try Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["+a", rule, url.path])
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(hasACL(url))
    }

    static let record = Data(#"{"t":"2026-12-03T12:00:00.000Z","s":"wireproxy","m":"artificial record"}"#.utf8 + [0x0A])

    @Test func theLogsDirectoryIsCreatedOnlyForTheCurrentUser() throws {
        let stand = try Stand()
        #expect(StorageProtection.secure(stand.logs) == .available)
        #expect(Self.mode(stand.logs) == 0o700)
        #expect(!Self.hasACL(stand.logs))
    }

    @Test func modesOfTheDirectoryAndOfSegmentsAreCorrected() throws {
        let stand = try Stand()
        try FileManager.default.createDirectory(at: stand.logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        try Self.record.write(to: stand.segment(1))
        chmod(stand.segment(1).path, 0o644)

        #expect(StorageProtection.secure(stand.logs) == .available)
        #expect(Self.mode(stand.logs) == 0o700)
        #expect(Self.mode(stand.segment(1)) == 0o600)
    }

    @Test func accessListsSetBeforeTheStartAreRemovedBeforeTheFirstReadAndWrite() throws {
        let stand = try Stand()
        try FileManager.default.createDirectory(at: stand.logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Self.record.write(to: stand.segment(1))
        chmod(stand.segment(1).path, 0o600)
        try Self.allowEveryone(stand.logs, inherited: true)
        try Self.allowEveryone(stand.segment(1))

        // Хранилище проверяет защиту при создании, до чтения и записи.
        let store = SegmentedLogStore(logs: stand.logs)
        #expect(store.state == .available)
        #expect(!Self.hasACL(stand.logs))
        #expect(!Self.hasACL(stand.segment(1)))
        #expect(store.latestRecords(limit: 10).map(\.text) == [Data("artificial record".utf8)])
    }

    @Test func anInheritedAccessListDoesNotReachANewSegment() throws {
        let stand = try Stand()
        let store = SegmentedLogStore(logs: stand.logs)
        #expect(store.state == .available)
        // Разрешающий наследуемый список появился после запуска приложения.
        try Self.allowEveryone(stand.logs, inherited: true)

        store.appendOutputLine(Data("first".utf8), receivedAt: Date())
        let segments = try FileManager.default.contentsOfDirectory(at: stand.logs, includingPropertiesForKeys: nil)
        #expect(segments.count == 1)
        for segment in segments {
            #expect(Self.mode(segment) == 0o600)
            #expect(!Self.hasACL(segment), "\(segment.lastPathComponent)")
        }
    }

    @Test func whenTheDirectoryCannotBeCorrectedTheStoreNeitherReadsNorWrites() throws {
        let stand = try Stand()
        try FileManager.default.createDirectory(at: stand.logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        try Self.record.write(to: stand.segment(1))
        // Каталог с флагом неизменяемости: исправить его права система не даёт.
        #expect(chflags(stand.logs.path, UInt32(UF_IMMUTABLE)) == 0)

        #expect(StorageProtection.secure(stand.logs) == .unavailable)
        let store = SegmentedLogStore(logs: stand.logs)
        #expect(store.state == .unavailable)
        #expect(store.latestRecords(limit: 10).isEmpty)
        store.appendOutputLine(Data("must not be written".utf8), receivedAt: Date())
        store.appendMessage(.configurationValidated, createdAt: Date())
        #expect(try Data(contentsOf: stand.segment(1)) == Self.record)
        #expect(try FileManager.default.contentsOfDirectory(atPath: stand.logs.path) == ["log-1.jsonl"])
    }

    /// Регрессия ревью US3 (блокер 1): сегмент с ведущим нулём в номере проверялся
    /// под чужим именем `log-1.jsonl`, а сам `log-01.jsonl` оставался доступен.
    @Test(arguments: [false, true])
    func theFoundSegmentItselfIsSecured(withCanonicalNeighbour: Bool) throws {
        let stand = try Stand()
        try FileManager.default.createDirectory(at: stand.logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let padded = stand.logs.appendingPathComponent("log-01.jsonl")
        try Self.record.write(to: padded)
        chmod(padded.path, 0o644)
        try Self.allowEveryone(padded)
        if withCanonicalNeighbour {
            try Self.record.write(to: stand.segment(1))
            chmod(stand.segment(1).path, 0o600)
        }

        #expect(StorageProtection.secure(stand.logs) == .available)
        #expect(Self.mode(padded) == 0o600)
        #expect(!Self.hasACL(padded))
    }

    @Test func aLogsPathThatIsASymbolicLinkIsNotTrusted() throws {
        let stand = try Stand()
        let elsewhere = stand.temporary.url.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(at: stand.logs, withDestinationURL: elsewhere)
        #expect(StorageProtection.secure(stand.logs) == .unavailable)
    }
}
