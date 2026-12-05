import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Событие завершения процесса, который не является дочерним (R-08).
@Suite struct ProcessExitMonitorTests {
    final class Counter: Sendable {
        private let value = Mutex(0)
        func increment() { value.withLock { $0 += 1 } }
        var count: Int { value.withLock { $0 } }

        func wait(for expected: Int, timeout: TimeInterval) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while count < expected, Date() < deadline { usleep(5000) }
            return count >= expected
        }
    }

    @Test func eventArrivesAfterTheExitOfAProcessAdoptedByPIDOne() throws {
        let fake = try FakeWireproxyInstallation()
        // Срок жизни с запасом: заглушка, удочерённая PID 1, не останется после теста.
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 60000}}"#)
        let pid = try fake.launchDetached()
        let signals = TestProcessSignals.system
        let token = try signals.token(pid)
        defer { signals.terminate(token) }
        let exits = Counter()
        let monitor = ProcessExitMonitor(pid: pid) { exits.increment() }
        defer { monitor.cancel() }

        // Пока процесс жив, события нет.
        #expect(!exits.wait(for: 1, timeout: 0.3))

        #expect(signals.send(.interrupt, to: token) == .delivered)
        #expect(exits.wait(for: 1, timeout: 5))
        usleep(200_000)
        #expect(exits.count == 1)
    }

    @Test func subscriptionMadeBeforeTheExitDoesNotLoseTheEvent() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 300, "exitCode": 3}}"#)
        let pid = try fake.launchDetached()
        // Заглушка завершается сама через 300 мс; сигнал — только если она ещё жива
        // и её токен получен. Без токена сигнала нет.
        let signals = TestProcessSignals.system
        let token = try? signals.token(pid)
        defer { if let token { signals.terminate(token) } }
        let exits = Counter()
        let monitor = ProcessExitMonitor(pid: pid) { exits.increment() }
        defer { monitor.cancel() }

        #expect(exits.wait(for: 1, timeout: 5))
        #expect(!FakeWireproxyInstallation.processExists(pid))
    }

    @Test func processAlreadyGoneAtSubscriptionGivesTheEvent() throws {
        let fake = try FakeWireproxyInstallation()
        // Срок жизни с запасом: заглушка, удочерённая PID 1, не останется после теста.
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 60000}}"#)
        let pid = try fake.launchDetached()
        let signals = TestProcessSignals.system
        let token = try signals.token(pid)
        signals.terminate(token)
        #expect(!FakeWireproxyInstallation.processExists(pid))
        let exits = Counter()

        let monitor = ProcessExitMonitor(pid: pid) { exits.increment() }
        defer { monitor.cancel() }

        #expect(exits.wait(for: 1, timeout: 5))
        usleep(200_000)
        #expect(exits.count == 1)
    }

    @Test func cancelledSubscriptionGivesNoEvent() throws {
        let fake = try FakeWireproxyInstallation()
        // Срок жизни с запасом: заглушка, удочерённая PID 1, не останется после теста.
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 60000}}"#)
        let pid = try fake.launchDetached()
        let signals = TestProcessSignals.system
        let token = try signals.token(pid)
        defer { signals.terminate(token) }
        let exits = Counter()
        let monitor = ProcessExitMonitor(pid: pid) { exits.increment() }

        monitor.cancel()
        signals.terminate(token)

        #expect(!exits.wait(for: 1, timeout: 0.5))
    }

    @Test func failureToGetProcessDetailsIsNotTakenForTheExit() throws {
        let fake = try FakeWireproxyInstallation()
        // Срок жизни с запасом: заглушка, удочерённая PID 1, не останется после теста.
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 60000}}"#)
        let pid = try fake.launchDetached()
        let signals = TestProcessSignals.system
        let token = try signals.token(pid)
        defer { signals.terminate(token) }
        let exits = Counter()
        let monitor = ProcessExitMonitor(pid: pid, lookup: { _ in .unavailable(systemErrorCode: EIO) }) { exits.increment() }
        defer { monitor.cancel() }

        // Процесс работает: отказ системы дать сведения завершения не подтверждает.
        #expect(!exits.wait(for: 1, timeout: 0.5))

        // Настоящее завершение по-прежнему приходит, один раз.
        #expect(signals.send(.interrupt, to: token) == .delivered)
        #expect(exits.wait(for: 1, timeout: 5))
        usleep(200_000)
        #expect(exits.count == 1)
    }

    @Test func processOfAnotherUserAtSubscriptionIsNotTakenForTheExit() {
        // PID 1 принадлежит другому пользователю и не завершается.
        let exits = Counter()
        let monitor = ProcessExitMonitor(pid: 1, lookup: { _ in .otherUser }) { exits.increment() }
        defer { monitor.cancel() }

        #expect(!exits.wait(for: 1, timeout: 0.5))
    }
}
