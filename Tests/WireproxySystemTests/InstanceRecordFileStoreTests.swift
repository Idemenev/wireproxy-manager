import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Файловое хранилище записи экземпляра (R-08, contracts/storage.md).
@Suite struct InstanceRecordFileStoreTests {
    static let secret = "wpm-test-password-91c4"

    static func launching() -> InstanceRecord {
        .launching(
            bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: "6F1B2C3D-0000-4000-8000-00000000A001",
            executablePath: "/Users/tester/awg-wireproxy/build/wireproxy",
            listeners: [.init(kind: .http, host: "127.0.0.1", port: 8088)],
            proxies: [
                .init(
                    kind: .http, host: "127.0.0.1", port: 8088,
                    usernameVariable: "WIREPROXY_MANAGER_HTTP_USERNAME_1",
                    passwordVariable: "WIREPROXY_MANAGER_HTTP_PASSWORD_1")
            ])
    }

    static func running() -> InstanceRecord {
        launching().running(
            pid: 4242, pidVersion: 215_414, processStartTime: ProcessStartTime(seconds: 1_796_040_001, microseconds: 123_456))
    }

    static func prepared() throws -> (TemporaryDirectory, AppDirectory, InstanceRecordFileStore) {
        let temporary = try TemporaryDirectory()
        let directory = AppDirectory(url: temporary.url.appendingPathComponent("WireproxyManager", isDirectory: true))
        try directory.prepare()
        return (temporary, directory, InstanceRecordFileStore(directory: directory))
    }

    @Test func missingFileMeansNoRecord() throws {
        let (_temporary, directory, store) = try Self.prepared()
        _ = _temporary
        #expect(store.read() == .absent)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.url.path).isEmpty)
    }

    @Test func launchingAndRunningRecordsAreSavedAndReadBack() throws {
        let (_temporary, directory, store) = try Self.prepared()
        _ = _temporary

        try store.save(Self.launching())
        #expect(store.read() == .record(Self.launching()))
        #expect(try TemporaryDirectory.permissions(of: directory.instanceRecordURL) == 0o600)

        try store.save(Self.running())
        #expect(store.read() == .record(Self.running()))
        #expect(InstanceRecordFileStore(directory: directory).read() == .record(Self.running()))
        #expect(try TemporaryDirectory.permissions(of: directory.instanceRecordURL) == 0o600)
        // Сохранение атомарно: в каталоге только сама запись, временных файлов нет.
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.url.path) == ["instance.json"])
    }

    @Test func fileHoldsOnlyAddressesAndVariableNames() throws {
        let (_temporary, directory, store) = try Self.prepared()
        _ = _temporary
        try store.save(Self.running())

        let text = try String(contentsOf: directory.instanceRecordURL, encoding: .utf8)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(Set(object.keys) == [
            "state", "bootSessionUUID", "launchMarker", "executablePath", "listeners", "proxies", "pid", "pidVersion",
            "processStartTime",
        ])
        let proxy = try #require((object["proxies"] as? [[String: Any]])?.first)
        #expect(Set(proxy.keys) == ["kind", "host", "port", "usernameVariable", "passwordVariable"])
        #expect(proxy["passwordVariable"] as? String == "WIREPROXY_MANAGER_HTTP_PASSWORD_1")
        #expect(!text.contains(Self.secret))
    }

    @Test func removingDeletesTheFileAndIsHarmlessWhenThereIsNone() throws {
        let (_temporary, directory, store) = try Self.prepared()
        _ = _temporary
        try store.save(Self.launching())

        try store.remove()
        #expect(!FileManager.default.fileExists(atPath: directory.instanceRecordURL.path))
        #expect(store.read() == .absent)
        try store.remove()
    }

    /// Содержимое, права и время изменения файла.
    static func fingerprint(_ url: URL) throws -> [String] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let data = (try? Data(contentsOf: url)) ?? Data()
        return [
            data.base64EncodedString(), "\(attributes[.posixPermissions] ?? "")", "\(attributes[.modificationDate] ?? "")",
        ]
    }

    @Test(arguments: [
        "not json at all",
        "",
        #"{"state":"launching"}"#,
        // Имя переменной вне фиксированного перечня.
        #"{"state":"launching","bootSessionUUID":"B","launchMarker":"6F1B2C3D-0000-4000-8000-00000000A001","executablePath":"/usr/local/bin/wireproxy","listeners":[],"proxies":[{"kind":"http","host":"127.0.0.1","port":8088,"usernameVariable":null,"passwordVariable":"GODEBUG"}]}"#,
        // Значение секрета на месте имени переменной.
        #"{"state":"launching","bootSessionUUID":"B","launchMarker":"6F1B2C3D-0000-4000-8000-00000000A001","executablePath":"/usr/local/bin/wireproxy","listeners":[],"proxies":[{"kind":"http","host":"127.0.0.1","port":8088,"usernameVariable":null,"passwordVariable":"wpm-test-password-91c4"}]}"#,
    ])
    func unparsableOrInvalidFileIsUnavailableAndStaysUntouched(content: String) throws {
        let (_temporary, directory, store) = try Self.prepared()
        _ = _temporary
        try Data(content.utf8).write(to: directory.instanceRecordURL)
        let before = try Self.fingerprint(directory.instanceRecordURL)

        #expect(store.read() == .unavailable)
        #expect(try Self.fingerprint(directory.instanceRecordURL) == before)
    }

    @Test func unreadableFileIsUnavailableAndStaysUntouched() throws {
        let (_temporary, directory, store) = try Self.prepared()
        _ = _temporary
        try store.save(Self.running())
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: directory.instanceRecordURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: directory.instanceRecordURL.path) }
        let before = try FileManager.default.attributesOfItem(atPath: directory.instanceRecordURL.path)

        #expect(store.read() == .unavailable)

        let after = try FileManager.default.attributesOfItem(atPath: directory.instanceRecordURL.path)
        #expect(after[.posixPermissions] as? NSNumber == 0o000)
        #expect(after[.modificationDate] as? Date == before[.modificationDate] as? Date)
        #expect(after[.size] as? NSNumber == before[.size] as? NSNumber)
    }

    @Test func directoryInPlaceOfTheFileIsUnavailable() throws {
        let (_temporary, directory, store) = try Self.prepared()
        _ = _temporary
        try FileManager.default.createDirectory(at: directory.instanceRecordURL, withIntermediateDirectories: false)

        #expect(store.read() == .unavailable)
        #expect(FileManager.default.fileExists(atPath: directory.instanceRecordURL.path))
    }

    @Test func failedSaveReportsTheErrorAndKeepsThePreviousRecord() throws {
        let (_temporary, directory, store) = try Self.prepared()
        _ = _temporary
        try store.save(Self.launching())
        // Каталог только для чтения: временный файл создать нельзя.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.url.path) }

        #expect(throws: InstanceRecordStoreFailure(systemErrorCode: EACCES)) {
            try store.save(Self.running())
        }
        #expect(store.read() == .record(Self.launching()))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.url.path) == ["instance.json"])
    }

    @Test func saveIsNotConfirmedWhenTheDirectoryCannotBeSynced() throws {
        let (_temporary, directory, store) = try Self.prepared()
        _ = _temporary
        // Каталог без права чтения: файл создаётся и переименовывается, но сам
        // каталог для сброса на диск не открывается.
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: directory.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.url.path) }

        #expect(throws: InstanceRecordStoreFailure(systemErrorCode: EACCES)) {
            try store.save(Self.launching())
        }
    }

    // MARK: - Символические ссылки на месте файлов записи

    /// Имитация штатного хранилища во временном каталоге теста: отдельный
    /// каталог приложения с записью работающего экземпляра.
    static func standardStorage(in temporary: TemporaryDirectory) throws -> AppDirectory {
        let directory = AppDirectory(
            url: temporary.url.appendingPathComponent("Library/Application Support/WireproxyManager", isDirectory: true))
        try directory.prepare()
        try InstanceRecordFileStore(directory: directory).save(running())
        return directory
    }

    static func isSymbolicLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    @Test func recordFileThatIsASymbolicLinkIsUnavailableAndItsTargetStaysUntouched() throws {
        let (temporary, directory, store) = try Self.prepared()
        let standard = try Self.standardStorage(in: temporary)
        let before = try Self.fingerprint(standard.instanceRecordURL)
        try FileManager.default.createSymbolicLink(at: directory.instanceRecordURL, withDestinationURL: standard.instanceRecordURL)

        // Запись другого хранилища не читается как своя и не считается отсутствующей.
        #expect(store.read() == .unavailable)
        #expect(Self.isSymbolicLink(directory.instanceRecordURL))
        #expect(try Self.fingerprint(standard.instanceRecordURL) == before)

        // Удаление убирает саму ссылку.
        try store.remove()
        #expect(!Self.isSymbolicLink(directory.instanceRecordURL))
        #expect(store.read() == .absent)
        #expect(try Self.fingerprint(standard.instanceRecordURL) == before)
    }

    @Test func temporaryFileThatIsASymbolicLinkFailsTheSaveAndItsTargetStaysUntouched() throws {
        let (temporary, directory, store) = try Self.prepared()
        let standard = try Self.standardStorage(in: temporary)
        let before = try Self.fingerprint(standard.instanceRecordURL)
        let temporaryFile = directory.url.appendingPathComponent("instance.json.tmp")
        try FileManager.default.createSymbolicLink(at: temporaryFile, withDestinationURL: standard.instanceRecordURL)

        #expect(throws: InstanceRecordStoreFailure(systemErrorCode: ELOOP)) {
            try store.save(Self.launching())
        }
        #expect(store.read() == .absent)
        #expect(Self.isSymbolicLink(temporaryFile))
        #expect(try Self.fingerprint(standard.instanceRecordURL) == before)
    }

    @Test func danglingLinkInPlaceOfTheTemporaryFileFailsTheSaveAndCreatesNothing() throws {
        let (temporary, directory, store) = try Self.prepared()
        let standard = try Self.standardStorage(in: temporary)
        let target = standard.url.appendingPathComponent("created-through-the-link")
        try FileManager.default.createSymbolicLink(
            at: directory.url.appendingPathComponent("instance.json.tmp"), withDestinationURL: target)

        #expect(throws: InstanceRecordStoreFailure(systemErrorCode: ELOOP)) {
            try store.save(Self.launching())
        }
        #expect(store.read() == .absent)
        #expect(try FileManager.default.contentsOfDirectory(atPath: standard.url.path) == ["instance.json"])
    }

    @Test func savingOverARecordLinkReplacesTheLinkAndLeavesItsTargetUntouched() throws {
        let (temporary, directory, store) = try Self.prepared()
        let standard = try Self.standardStorage(in: temporary)
        let before = try Self.fingerprint(standard.instanceRecordURL)
        try FileManager.default.createSymbolicLink(at: directory.instanceRecordURL, withDestinationURL: standard.instanceRecordURL)

        try store.save(Self.launching())

        #expect(!Self.isSymbolicLink(directory.instanceRecordURL))
        #expect(store.read() == .record(Self.launching()))
        #expect(try Self.fingerprint(standard.instanceRecordURL) == before)
    }
}
