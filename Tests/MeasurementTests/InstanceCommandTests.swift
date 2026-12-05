import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// `wpm-measure instance` (T151, ревью Polish №1, замечание 8): PID
/// управляемого процесса печатается, только если принадлежность подтверждена
/// записью экземпляра и audit token. Стенд — изолированная заглушка
/// `SuspensionTests` во временном каталоге.
@Suite(.serialized) struct InstanceCommandTests {
    typealias Stand = SuspensionTests.Stand

    static func run(_ directory: URL) throws -> NetworkScriptsTests.Outcome {
        try NetworkScriptsTests.run(SuspensionTests.measure(), ["instance", "--app-directory", directory.path])
    }

    @Test func theRecordedInstanceIsConfirmedWithItsPID() throws {
        let stand = try Stand()
        let outcome = try Self.run(stand.directory.url)
        #expect(outcome.exitCode == 0)
        #expect(outcome.output.contains("instance=confirmed pid=\(stand.stub.pid) pid_version=\(stand.stub.token.pidVersion)"))
    }

    @Test func anotherMarkerIsNotConfirmedAndNoPIDIsPrinted() throws {
        let stand = try Stand()
        var record = try Stand.record(of: stand.stub)
        record.launchMarker = UUID().uuidString
        try stand.save(record)
        let outcome = try Self.run(stand.directory.url)
        #expect(outcome.exitCode == 2)
        #expect(outcome.output.contains("instance=unconfirmed"))
        #expect(!outcome.output.contains("pid="))
    }

    @Test func noRecordIsReportedAsNone() throws {
        let temporary = try TemporaryDirectory(prefix: "wpm-instance")
        let outcome = try Self.run(temporary.url)
        #expect(outcome.exitCode == 2)
        #expect(outcome.output.contains("instance=none"))
    }

    /// Регрессия (ревью Polish №2, замечание 7): FIFO на месте записи — не
    /// ожидание писателя, а отказ: `instance=unconfirmed`, сразу.
    @Test(.timeLimit(.minutes(1))) func aFIFOInPlaceOfTheRecordIsUnconfirmedWithoutBlocking() throws {
        let stand = try Stand()
        try FileManager.default.removeItem(at: stand.recordURL)
        try #require(mkfifo(stand.recordURL.path, 0o600) == 0)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try SuspensionTests.measure())
        process.arguments = ["instance", "--app-directory", stand.directory.url.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let token = try TestProcessSignals.system.token(process.processIdentifier)
        defer { TestProcessSignals.system.terminate(token) }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        #expect(!process.isRunning, "wpm-measure instance blocked on the FIFO")
        guard !process.isRunning else { return }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(process.terminationStatus == 2)
        #expect(text.contains("instance=unconfirmed"))
    }
}
