import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Сигналы по audit token на настоящих процессах заглушки (R-08).
@Suite struct AuditTokenSignalSenderTests {
    /// Срок жизни заглушки с запасом: если сигнал по токену не отправлен, она завершится сама.
    static let lifetime = #"{"run": {"exitAfterMilliseconds": 60000}}"#

    static func waitForExit(_ process: Process, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(5000) }
        return !process.isRunning
    }

    @Test func interruptByTokenReachesTheProcess() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let process = try fake.launch()
        let token = try SystemProcessInspector().token(forPID: process.processIdentifier).get()
        defer { TestProcessSignals.system.terminate(token) }
        _ = try fake.waitForJournal(count: 1)

        #expect(AuditTokenSignalSender().send(.interrupt, to: token) == .delivered)

        try #require(Self.waitForExit(process))
        #expect(process.terminationReason == .exit)
        #expect(process.terminationStatus == 0)
    }

    @Test func killByTokenEndsAProcessThatIgnoresInterrupt() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"ignoreInterrupt": true, "exitAfterMilliseconds": 60000}}"#)
        let process = try fake.launch()
        let token = try SystemProcessInspector().token(forPID: process.processIdentifier).get()
        defer { TestProcessSignals.system.terminate(token) }
        _ = try fake.waitForJournal(count: 1)
        let sender = AuditTokenSignalSender()

        #expect(sender.send(.interrupt, to: token) == .delivered)
        #expect(!Self.waitForExit(process, timeout: 0.3))

        #expect(sender.send(.kill, to: token) == .delivered)
        try #require(Self.waitForExit(process))
        #expect(process.terminationReason == .uncaughtSignal)
        #expect(process.terminationStatus == SIGKILL)
    }

    @Test func tokenWithAWrongPIDVersionIsRefusedAndTheProcessKeepsRunning() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let process = try fake.launch()
        let token = try SystemProcessInspector().token(forPID: process.processIdentifier).get()
        defer { TestProcessSignals.system.terminate(token) }
        _ = try fake.waitForJournal(count: 1)
        var stale = token
        stale.pidVersion = token.pidVersion &- 1
        stale.words[7] = UInt32(bitPattern: stale.pidVersion)
        let sender = AuditTokenSignalSender()

        for signal in [ProcessSignal.interrupt, .kill] {
            let outcome = sender.send(signal, to: stale)
            #expect(outcome != .delivered)
            #expect(outcome == .noSuchProcess)
        }
        #expect(!Self.waitForExit(process, timeout: 0.3))
        // Настоящий токен по-прежнему действует.
        #expect(sender.send(.interrupt, to: token) == .delivered)
        #expect(Self.waitForExit(process))
    }

    @Test func signalAfterTheProcessExitedReportsNoSuchProcess() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let process = try fake.launch()
        let token = try SystemProcessInspector().token(forPID: process.processIdentifier).get()
        _ = try fake.waitForJournal(count: 1)
        TestProcessSignals.system.terminate(token)
        process.waitUntilExit()

        #expect(AuditTokenSignalSender().send(.interrupt, to: token) == .noSuchProcess)
        #expect(AuditTokenSignalSender().send(.kill, to: token) == .noSuchProcess)
    }

    @Test func tokenOfAProcessAdoptedByPIDOneWorks() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let pid = try fake.launchDetached()
        let token = try SystemProcessInspector().token(forPID: pid).get()
        defer { TestProcessSignals.system.terminate(token) }

        #expect(AuditTokenSignalSender().send(.interrupt, to: token) == .delivered)

        let deadline = Date().addingTimeInterval(5)
        while FakeWireproxyInstallation.processExists(pid), Date() < deadline { usleep(5000) }
        #expect(!FakeWireproxyInstallation.processExists(pid))
    }

    @Test func malformedTokenIsNotSent() {
        let token = ProcessToken(pid: getpid(), pidVersion: 1, words: [1, 2, 3])
        #expect(AuditTokenSignalSender().send(.kill, to: token) == .failed(systemErrorCode: nil))
    }
}
