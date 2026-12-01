import Testing
import TestSupport
import WireproxyCore

/// Решение при запуске приложения (R-09, US1-33, US1-53, TR-007).
@Suite struct StartupDecisionTests {
    static let lockPath = "/Users/tester/Library/Application Support/WireproxyManager/instance.lock"

    @Test func acquiredLockLetsTheApplicationProceed() {
        let lock = FakeInstanceLock(outcome: .acquired)

        let decision = StartupDecision.evaluate(lock: lock, lockFilePath: Self.lockPath)

        #expect(decision == .proceed)
        #expect(decision.exitCode == nil)
        #expect(decision.message == nil)
        #expect(lock.attempts == 1)
    }

    @Test func busyLockEndsTheCopySilentlyWithCodeZero() {
        let lock = FakeInstanceLock(outcome: .busy)

        let decision = StartupDecision.evaluate(lock: lock, lockFilePath: Self.lockPath)

        #expect(decision == .exitSilently)
        #expect(decision.exitCode == 0)
        #expect(decision.message == nil)
        #expect(lock.attempts == 1)
    }

    @Test func systemErrorShowsTheCatalogueMessageAndEndsWithNonZeroCode() throws {
        let lock = FakeInstanceLock(outcome: .systemError(code: 13))

        let decision = StartupDecision.evaluate(lock: lock, lockFilePath: Self.lockPath)

        let expected = DiagnosticMessage.singleInstanceCheckFailed(
            SingleInstanceFailureDetails(
                lockFile: try #require(FilePath(Self.lockPath)), error: SystemErrorInfo(category: .posix, code: 13)))
        #expect(decision == .exitWithMessage(expected))
        #expect(decision.message == expected)
        #expect((decision.exitCode ?? 0) != 0)
        #expect(
            decision.message.map(MessageCatalogue.text(for:))
                == "Wireproxy Manager cannot start: single-instance check failed. File: \(Self.lockPath). Error: POSIX 13.")
        // Повторных попыток нет.
        #expect(lock.attempts == 1)
    }

    @Test func systemErrorWithoutCodeGivesTheGeneralMessage() {
        let lock = FakeInstanceLock(outcome: .systemError(code: nil))

        let decision = StartupDecision.evaluate(lock: lock, lockFilePath: Self.lockPath)

        #expect(decision == .exitWithMessage(.singleInstanceCheckFailed(nil)))
        #expect(
            decision.message.map(MessageCatalogue.text(for:))
                == "Wireproxy Manager cannot start: single-instance check failed.")
        #expect((decision.exitCode ?? 0) != 0)
    }

    /// Запись экземпляра не читается и сигналы не отправляются, если запуск не
    /// продолжается: продолжение запуска вызывается только при `proceed`.
    @Test(arguments: [InstanceLockOutcome.busy, .systemError(code: 13), .systemError(code: nil)])
    func recordIsNotReadAndNoSignalIsSentUnlessTheLockIsAcquired(outcome: InstanceLockOutcome) {
        let store = FakeInstanceRecordStore()
        let signals = FakeSignalSender()
        let token = ProcessToken(pid: 4242, pidVersion: 7, words: [])

        let decision = StartupDecision.evaluate(lock: FakeInstanceLock(outcome: outcome), lockFilePath: Self.lockPath)
        decision.whenProceeding {
            _ = store.read()
            _ = signals.send(.interrupt, to: token)
        }

        #expect(store.operations.isEmpty)
        #expect(signals.sent.isEmpty)
    }

    @Test func continuationRunsWhenTheLockIsAcquired() {
        let store = FakeInstanceRecordStore()

        StartupDecision.evaluate(lock: FakeInstanceLock(outcome: .acquired), lockFilePath: Self.lockPath)
            .whenProceeding { _ = store.read() }

        #expect(store.operations == [.read])
    }
}
