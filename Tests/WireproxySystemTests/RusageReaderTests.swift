import Darwin
import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Чтение показателей процесса (R-13, R-17, R-18; FR-030): заглушки известной
/// нагрузки — 100 % и 50 % одного ядра и простой — дают значения в пределах
/// ±10 процентных пунктов за пятисекундный интервал; удержание 150 МиБ —
/// physical footprint в пределах 10 %. Только собственные процессы теста.
@Suite(.serialized) struct RusageReaderTests {
    static let held = 150 * 1_048_576
    /// Срок жизни заглушки с запасом: тесты набора идут около 7 секунд. Если
    /// audit token получить не удалось и сигнал не отправлен, заглушка
    /// завершится сама (`run.exitAfterMilliseconds`).
    static let lifetime = 60_000

    /// Заглушка с нагрузкой; процесс теста, завершается по своему PID.
    final class Stub {
        let installation: FakeWireproxyInstallation
        let process: Process
        /// Audit token, зафиксированный сразу после запуска: сигнал — только этому экземпляру.
        let token: ProcessToken?

        init(cpuShare: Double?, holdBytes: Int? = nil) throws {
            installation = try FakeWireproxyInstallation()
            var run: [String] = [#""exitAfterMilliseconds": \#(RusageReaderTests.lifetime)"#]
            if let cpuShare { run.append(#""cpuShare": \#(cpuShare)"#) }
            if let holdBytes { run.append(#""holdBytes": \#(holdBytes)"#) }
            try installation.writeControl(#"{"run": {\#(run.joined(separator: ", "))}}"#)
            process = try installation.launch()
            token = try? SystemProcessInspector().token(forPID: process.processIdentifier).get()
            _ = try installation.waitForJournal(count: 1)
        }

        deinit { stop() }

        func stop() { FakeWireproxyInstallation.stop(process, token: token, sender: AuditTokenSignalSender()) }

        var pid: Int32 { process.processIdentifier }
    }

    static func sample(_ reader: RusageReader, _ pid: Int32) throws -> MetricsSample {
        let usage = try #require(reader.usage(ofPID: pid))
        return MetricsSample(usage: usage, at: SystemClock().now())
    }

    @Test(.timeLimit(.minutes(1))) func theLoadOfKnownStubsIsReadWithinTheTolerance() throws {
        let reader = RusageReader()
        let full = try Stub(cpuShare: 1)
        let half = try Stub(cpuShare: 0.5)
        let idle = try Stub(cpuShare: nil)
        // Нагрузка устанавливается; затем пятисекундный интервал, как в меню.
        Thread.sleep(forTimeInterval: 0.5)
        let before = try [full, half, idle].map { try Self.sample(reader, $0.pid) }
        Thread.sleep(forTimeInterval: 5)
        let after = try [full, half, idle].map { try Self.sample(reader, $0.pid) }
        let now = Date()
        let loads = zip(before, after).compactMap {
            MetricsCalculator.metrics(from: $0, to: $1, startedAt: now, now: now)?.cpuPercent
        }
        print("RusageReader: loads=\(loads.map { String(format: "%.1f", $0) })")
        try #require(loads.count == 3)
        #expect((90...110).contains(loads[0]), "full core: \(loads[0])")
        #expect((40...60).contains(loads[1]), "half core: \(loads[1])")
        #expect((0...10).contains(loads[2]), "idle: \(loads[2])")
    }

    @Test(.timeLimit(.minutes(1))) func theHeldMemoryIsReadWithinTenPercent() throws {
        let stub = try Stub(cpuShare: nil, holdBytes: Self.held)
        Thread.sleep(forTimeInterval: 0.5)
        let usage = try #require(RusageReader().usage(ofPID: stub.pid))
        let ratio = Double(usage.physicalFootprintBytes) / Double(Self.held)
        print("RusageReader: footprint=\(usage.physicalFootprintBytes) ratio=\(String(format: "%.3f", ratio))")
        #expect((0.9...1.1).contains(ratio))
    }

    @Test func aProcessThatEndedGivesNothing() throws {
        let stub = try Stub(cpuShare: nil)
        #expect(RusageReader().usage(ofPID: stub.pid) != nil)
        let pid = stub.pid
        stub.stop()
        #expect(RusageReader().usage(ofPID: pid) == nil)
    }
}
