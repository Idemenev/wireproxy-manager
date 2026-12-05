import Darwin
import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem
import wpm_measure

/// Проверка аргументов управляемого процесса в `wpm-measure records`
/// (`Scripts/check-manager-records.sh`; ревью US3, блокер 5): аргументы
/// берутся у ядра у процесса, принадлежность которого подтверждена записью
/// экземпляра. Неудача получения аргументов успехом не считается. Испытания —
/// на собственной заглушке теста с маркером экземпляра во временном каталоге.
@Suite(.serialized) struct ManagerRecordsArgumentsTests {
    typealias Stand = SuspensionTests.Stand
    typealias Stub = SuspensionTests.Stub

    /// Регрессия целевого ревью US3 №5: записи приложения совпали, а аргументы
    /// неожиданные — сообщения об успехе нет.
    @Test func theSuccessMessageNeedsTheArgumentsToo() throws {
        let stand = try Stand(stub: try Stub(arguments: ["-c", "/dev/stdin", "-s"]))
        let logs = stand.directory.url.appendingPathComponent("Logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let record = LogRecord(timestamp: Date(timeIntervalSince1970: 1_796_299_588), source: .manager, text: Data("Configuration validated".utf8))
        try record.encodedLine().write(to: logs.appendingPathComponent("log-1.jsonl"))
        let process = Process()
        process.executableURL = try FakeWireproxyInstallation.builtProductURL(named: "wpm-measure")
        process.arguments = ["records", "--app-directory", stand.directory.url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 1)
        #expect(output.contains("process arguments: unexpected"))
        #expect(!output.contains("all manager records match the catalogue"))
    }

    @Test func withoutAnInstanceRecordThereIsNoRunningInstance() throws {
        let temporary = try TemporaryDirectory(prefix: "wpm-records")
        #expect(ManagerRecords.checkArguments(appDirectory: temporary.url) == .noInstance)
    }

    @Test func theArgumentsOfTheOwnProcessAreChecked() throws {
        let expected = try Stand()
        #expect(ManagerRecords.checkArguments(appDirectory: expected.directory.url) == .expected)

        let extra = try Stand(stub: try Stub(arguments: ["-c", "/dev/stdin", "-s"]))
        #expect(ManagerRecords.checkArguments(appDirectory: extra.directory.url) == .unexpected)

        // Аргументы сравниваются по отдельности, а не строкой через пробел.
        let joined = try Stand(stub: try Stub(arguments: ["-c /dev/stdin"]))
        #expect(ManagerRecords.checkArguments(appDirectory: joined.directory.url) == .unexpected)
    }

    /// Регрессия ревью US3 (блокер 5): аргументы не получены — прежний скрипт
    /// считал это отсутствием экземпляра, то есть успехом.
    @Test func aProcessThatIsNotConfirmedIsNotAPass() throws {
        // Запись указывает на процесс с другим маркером: принадлежность не подтверждена.
        let stand = try Stand()
        var record = try Stand.record(of: stand.stub)
        record.launchMarker = UUID().uuidString
        try stand.save(record)
        #expect(ManagerRecords.checkArguments(appDirectory: stand.directory.url) == .notVerified)

        // Регрессия целевого ревью US3 №5: процесс сменился, пока читались
        // аргументы, — повторная проверка принадлежности это обнаруживает.
        let replaced = try Stand()
        let stub = replaced.stub.token
        let check = ManagerRecords.checkArguments(appDirectory: replaced.directory.url) { pid in
            let arguments = SystemProcessInspector.launchArguments(ofPID: pid)
            // Заглушка стенда завершается по токену запуска, не по PID из записи.
            if pid == stub.pid { TestProcessSignals.system.terminate(stub) }
            return arguments
        }
        #expect(check == .notVerified)

        // Запись не читается: доступна группе — отказ, а не «экземпляра нет».
        let unreadable = try Stand()
        chmod(unreadable.recordURL.path, 0o644)
        #expect(ManagerRecords.checkArguments(appDirectory: unreadable.directory.url) == .notVerified)
    }
}
