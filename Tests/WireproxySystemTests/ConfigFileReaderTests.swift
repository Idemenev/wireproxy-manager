import CryptoKit
import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Чтение файлов конфигурации по дескриптору (R-05, data-model.md `ConfigSource`).
@Suite struct ConfigFileReaderTests {
    static let text = "[Interface]\nPrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=\n"

    /// Файл во временном каталоге с заданным содержимым и правами.
    static func file(_ name: String = "proxy.ini", in directory: TemporaryDirectory, content: Data = Data(text.utf8), mode: Int = 0o600) throws -> URL {
        let url = directory.url.appendingPathComponent(name)
        try content.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url
    }

    /// Содержимое, права и время изменения файла.
    static func fingerprint(_ url: URL) throws -> [String] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return [
            try Data(contentsOf: url).base64EncodedString(), "\(attributes[.posixPermissions] ?? "")",
            "\(attributes[.modificationDate] ?? "")",
        ]
    }

    static func identity(_ url: URL) throws -> (device: UInt64, inode: UInt64) {
        var status = stat()
        try #require(stat(url.path, &status) == 0)
        return (UInt64(status.st_dev), UInt64(status.st_ino))
    }

    @Test func regularFileOfTheUserIsReadWithItsIdentity() throws {
        let directory = try TemporaryDirectory()
        let url = try Self.file(in: directory)
        let before = try Self.fingerprint(url)

        let content = try SystemConfigFileReader().read(path: url.path).get()

        #expect(content.path == url.path)
        #expect(content.data == Data(Self.text.utf8))
        #expect(content.device == (try Self.identity(url)).device)
        #expect(content.inode == (try Self.identity(url)).inode)
        let source = ConfigSource(content)
        #expect(source.path == url.path)
        #expect(source.inode == content.inode && source.device == content.device)
        #expect(source.contentDigest == SHA256.hash(data: Data(Self.text.utf8)).map { String(format: "%02x", $0) }.joined())
        // Файл пользователя и его права не изменены.
        #expect(try Self.fingerprint(url) == before)

        // Файл только для чтения владельцем и пустой файл тоже принимаются.
        let readOnly = try Self.file("read-only.ini", in: directory, mode: 0o400)
        #expect(try SystemConfigFileReader().read(path: readOnly.path).get().data == Data(Self.text.utf8))
        let empty = try Self.file("empty.ini", in: directory, content: Data())
        #expect(try SystemConfigFileReader().read(path: empty.path).get().data.isEmpty)
    }

    @Test func fileOfAnotherOwnerIsRefused() {
        // `/etc/hosts` принадлежит другому пользователю.
        #expect(SystemConfigFileReader().read(path: "/etc/hosts") == .failure(.foreignOwner))
    }

    @Test(arguments: [0o640, 0o620, 0o610, 0o604, 0o602, 0o601, 0o644, 0o666, 0o777])
    func fileAccessibleByGroupOrOthersIsRefused(mode: Int) throws {
        let directory = try TemporaryDirectory()
        let url = try Self.file(in: directory, mode: mode)
        let before = try Self.fingerprint(url)

        #expect(SystemConfigFileReader().read(path: url.path) == .failure(.accessibleByGroupOrOthers))
        #expect(try Self.fingerprint(url) == before)
    }

    @Test func fileWithAnAccessControlListIsRefused() throws {
        let directory = try TemporaryDirectory()
        let url = try Self.file(in: directory)
        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["+a", "everyone deny delete", url.path]
        try chmod.run()
        chmod.waitUntilExit()
        try #require(chmod.terminationStatus == 0)
        // В битах доступа список не виден.
        #expect(try TemporaryDirectory.permissions(of: url) == 0o600)
        let before = try Self.fingerprint(url)

        #expect(SystemConfigFileReader().read(path: url.path) == .failure(.hasACL))
        #expect(try Self.fingerprint(url) == before)
    }

    @Test func fileLargerThanOneMebibyteIsRefused() throws {
        let directory = try TemporaryDirectory()
        let limit = try Self.file("limit.ini", in: directory, content: Data(repeating: 0x23, count: 1 << 20))
        let larger = try Self.file("larger.ini", in: directory, content: Data(repeating: 0x23, count: (1 << 20) + 1))

        #expect(SystemConfigFileReader.sizeLimit == 1_048_576)
        #expect(try SystemConfigFileReader().read(path: limit.path).get().data.count == 1 << 20)
        #expect(SystemConfigFileReader().read(path: larger.path) == .failure(.tooLarge))
    }

    @Test func symbolicLinkIsFollowedAndItsTargetIsChecked() throws {
        let directory = try TemporaryDirectory()
        let target = try Self.file("target.ini", in: directory)
        let open = try Self.file("open.ini", in: directory, mode: 0o644)
        let link = directory.url.appendingPathComponent("proxy.ini")
        let toOpen = directory.url.appendingPathComponent("open-link.ini")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try FileManager.default.createSymbolicLink(at: toOpen, withDestinationURL: open)

        let content = try SystemConfigFileReader().read(path: link.path).get()
        // Путь — как задан; идентичность — у файла, который фактически открыт.
        #expect(content.path == link.path)
        #expect(content.inode == (try Self.identity(target)).inode)
        #expect(content.data == Data(Self.text.utf8))
        #expect(SystemConfigFileReader().read(path: toOpen.path) == .failure(.accessibleByGroupOrOthers))
    }

    @Test func replacingTheLinkTargetAfterOpeningDoesNotChangeWhatIsRead() throws {
        let directory = try TemporaryDirectory()
        let target = try Self.file("target.ini", in: directory)
        let other = try Self.file("other.ini", in: directory, content: Data("[Interface]\nPrivateKey = b3RoZXI=\n".utf8))
        let link = directory.url.appendingPathComponent("proxy.ini")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let reader = SystemConfigFileReader(afterRead: {
            // Цель ссылки подменена, пока файл открыт.
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        })

        let content = try reader.read(path: link.path).get()

        // Проверен и прочитан один и тот же файл — тот, что был открыт.
        #expect(content.data == Data(Self.text.utf8))
        #expect(content.inode == (try Self.identity(target)).inode)
        #expect(content.inode != (try Self.identity(other)).inode)
        // Следующее чтение видит уже другой файл: сверка перед запуском это обнаружит.
        #expect(try SystemConfigFileReader().read(path: link.path).get().inode == (try Self.identity(other)).inode)
    }

    @Test func namedPipeDirectoryAndMissingFileAreRefusedWithoutWaiting() throws {
        let directory = try TemporaryDirectory()
        let pipe = directory.url.appendingPathComponent("pipe.ini")
        try #require(mkfifo(pipe.path, 0o600) == 0)
        let unreadable = try Self.file("unreadable.ini", in: directory, mode: 0o000)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
        let started = Date()

        // У канала нет пишущей стороны: открытие с ожиданием остановило бы приложение.
        #expect(SystemConfigFileReader().read(path: pipe.path) == .failure(.notRegularFile))
        #expect(SystemConfigFileReader().read(path: directory.url.path) == .failure(.notRegularFile))
        #expect(SystemConfigFileReader().read(path: "/dev/null") == .failure(.notRegularFile))
        #expect(SystemConfigFileReader().read(path: directory.url.appendingPathComponent("missing.ini").path) == .failure(.missingOrUnreadable))
        #expect(SystemConfigFileReader().read(path: unreadable.path) == .failure(.missingOrUnreadable))
        #expect(SystemConfigFileReader().read(path: "") == .failure(.missingOrUnreadable))
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func fileChangedWhileBeingReadIsReadAgainAndThenRefused() throws {
        let directory = try TemporaryDirectory()
        let url = try Self.file(in: directory)
        let changes = Mutex(0)
        func appending(limit: Int) -> SystemConfigFileReader {
            SystemConfigFileReader(afterRead: {
                let count = changes.withLock { value -> Int in
                    value += 1
                    return value
                }
                guard count <= limit, let handle = FileHandle(forWritingAtPath: url.path) else { return }
                handle.seekToEndOfFile()
                handle.write(Data("# change \(count)\n".utf8))
                try? handle.close()
            })
        }

        // Одно изменение: чтение повторяется и даёт новое содержимое целиком.
        let once = try appending(limit: 1).read(path: url.path).get()
        #expect(once.data == Data((Self.text + "# change 1\n").utf8))
        #expect(changes.withLock { $0 } == 2)

        // Файл меняется при каждой попытке: после трёх попыток — отказ.
        changes.withLock { $0 = 0 }
        #expect(appending(limit: 100).read(path: url.path) == .failure(.changedWhileReading))
        #expect(changes.withLock { $0 } == 3)
    }

    // MARK: - Права и список доступа изменились после чтения

    @Test(arguments: [0o640, 0o604, 0o644, 0o660])
    func accessOpenedToGroupOrOthersAfterReadingIsRefused(mode: Int) throws {
        let directory = try TemporaryDirectory()
        let url = try Self.file(in: directory)
        let reader = SystemConfigFileReader(afterRead: {
            // Права изменены, пока файл открыт: время изменения содержимого при этом прежнее.
            try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        })

        #expect(reader.read(path: url.path) == .failure(.accessibleByGroupOrOthers))
        #expect(try Data(contentsOf: url) == Data(Self.text.utf8))
    }

    @Test func accessControlListAddedAfterReadingIsRefused() throws {
        let directory = try TemporaryDirectory()
        let url = try Self.file(in: directory)
        let reader = SystemConfigFileReader(afterRead: {
            let chmod = Process()
            chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
            chmod.arguments = ["+a", "everyone deny delete", url.path]
            try? chmod.run()
            chmod.waitUntilExit()
        })

        #expect(reader.read(path: url.path) == .failure(.hasACL))
        // Биты доступа остались прежними: список в них не виден.
        #expect(try TemporaryDirectory.permissions(of: url) == 0o600)
    }

    @Test func ownerOnlyChangeOfModeAfterReadingIsStillAccepted() throws {
        // Файл остаётся доступным только владельцу: это не нарушение.
        let directory = try TemporaryDirectory()
        let url = try Self.file(in: directory)
        let reader = SystemConfigFileReader(afterRead: {
            try? FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        })

        #expect(try reader.read(path: url.path).get().data == Data(Self.text.utf8))
    }
}
