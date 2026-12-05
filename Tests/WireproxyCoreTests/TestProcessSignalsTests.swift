import Darwin
import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore

/// Уборка тестовых процессов (ревью Polish №1, замечание 11): неподтверждённая
/// уборка сообщается, ошибка чтения сведений завершением не считается. На
/// подставных инспекторе и отправителе: сигналы никому не отправляются.
@Suite struct TestProcessSignalsTests {
    /// Токен собственного процесса теста: процесс заведомо жив.
    static let alive = ProcessToken(pid: getpid(), pidVersion: 7, words: [0, 0, 0, 0, 0, Swift.UInt32(getpid()), 0, 7])

    final class Reports: Sendable {
        let values = Mutex<[String]>([])
        var all: [String] { values.withLock { $0 } }
        func add(_ text: String) { values.withLock { $0.append(text) } }
    }

    static func signals(_ inspector: FakeProcessInspector, _ sender: FakeSignalSender, _ reports: Reports) -> TestProcessSignals {
        TestProcessSignals(inspector: inspector, sender: sender, report: { reports.add($0) })
    }

    /// Регрессия: ошибка чтения токена считалась исчезновением процесса.
    @Test func aTokenThatCannotBeReadIsNotTakenForAnEndedProcess() {
        let inspector = FakeProcessInspector()
        inspector.setDefaultToken(.failure(.unavailable(systemErrorCode: EIO)))
        let signals = Self.signals(inspector, FakeSignalSender(), Reports())
        #expect(!signals.isGone(Self.alive))
    }

    /// Регрессия: сигнал не доставлен — уборка не подтверждена и сообщается.
    @Test func anUndeliveredSignalIsReported() {
        let inspector = FakeProcessInspector()
        inspector.setDefaultToken(.success(Self.alive))
        let sender = FakeSignalSender()
        sender.setOutcome(.failed(systemErrorCode: EPERM), for: .kill)
        let reports = Reports()
        let result = Self.signals(inspector, sender, reports).terminate(Self.alive, timeout: 0.05)
        #expect(result != .confirmed)
        #expect(reports.all.count == 1)
    }

    /// Регрессия: процесс пережил ожидание — уборка не подтверждена и сообщается.
    @Test func aProcessThatOutlivesTheWaitIsReported() {
        let inspector = FakeProcessInspector()
        inspector.setDefaultToken(.success(Self.alive))
        let reports = Reports()
        let result = Self.signals(inspector, FakeSignalSender(), reports).terminate(Self.alive, timeout: 0.05)
        #expect(result != .confirmed)
        #expect(reports.all.count == 1)
    }

    /// Регрессия: перечень процессов не получен — уборка не подтверждена и сообщается.
    @Test func aFailedListingIsReported() {
        let inspector = FakeProcessInspector()
        inspector.setCandidates(.failure(.unavailable(systemErrorCode: EIO)))
        let reports = Reports()
        let result = Self.signals(inspector, FakeSignalSender(), reports).terminateAll(startedFrom: "/private/tmp/wpm-fake/FakeWireproxy")
        #expect(result != .confirmed)
        #expect(reports.all.count == 1)
    }

    /// Регрессия (ревью Polish №2, замечание 6): сведения о найденном
    /// кандидате не прочитаны (EIO) — уборка не подтверждена и сообщается.
    @Test func anInspectionErrorForAFoundCandidateIsReported() {
        let path = "/private/tmp/wpm-fake/FakeWireproxy"
        for traitsFail in [false, true] {
            let inspector = FakeProcessInspector()
            inspector.setCandidates(.success([getpid()]))
            if traitsFail {
                inspector.setDefaultToken(.success(Self.alive))
                inspector.setTraits([.failure(.unavailable(systemErrorCode: EIO))], forPID: getpid())
            } else {
                inspector.setDefaultToken(.failure(.unavailable(systemErrorCode: EIO)))
            }
            let reports = Reports()
            let sender = FakeSignalSender()
            let result = Self.signals(inspector, sender, reports).terminateAll(startedFrom: path)
            #expect(result != .confirmed, "traits fail: \(traitsFail)")
            #expect(reports.all.count == 1, "traits fail: \(traitsFail)")
            #expect(sender.sent.isEmpty)
        }
    }

    /// Защитный: подтверждённое отсутствие — не ошибка.
    @Test func aConfirmedAbsenceIsNotReported() {
        let inspector = FakeProcessInspector()
        inspector.setDefaultToken(.failure(.noSuchProcess))
        let sender = FakeSignalSender()
        sender.setOutcome(.noSuchProcess, for: .kill)
        let reports = Reports()
        let signals = Self.signals(inspector, sender, reports)
        #expect(signals.terminate(Self.alive) == .confirmed)
        #expect(signals.isGone(Self.alive))
        inspector.setCandidates(.success([]))
        #expect(signals.terminateAll(startedFrom: "/private/tmp/wpm-fake/FakeWireproxy") == .confirmed)
        #expect(reports.all.isEmpty)
    }
}
