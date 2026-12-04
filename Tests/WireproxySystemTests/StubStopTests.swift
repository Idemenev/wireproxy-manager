import Darwin
import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Остановка заглушки по audit token (целевое ревью US4 №2, замечание 3):
/// сигнал получает только экземпляр с токеном, зафиксированным при запуске.
/// Только собственные процессы теста.
@Suite struct StubStopTests {
    /// Регрессия: прежняя остановка отправляла сигнал по PID. Токен другого
    /// экземпляра под тем же PID (другая версия PID) — сигнала нет, процесс работает.
    @Test(.timeLimit(.minutes(1))) func aTokenOfAnotherInstanceSendsNoSignal() throws {
        let fake = try FakeWireproxyInstallation()
        // Срок жизни с запасом: без audit token заглушка завершится сама.
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 60000}}"#)
        let process = try fake.launch()
        let token = try SystemProcessInspector().token(forPID: process.processIdentifier).get()
        defer { FakeWireproxyInstallation.stop(process, token: token, sender: AuditTokenSignalSender()) }
        _ = try fake.waitForJournal(count: 1)

        // Версия PID — восьмое слово audit token.
        var words = token.words
        words[7] = words[7] &+ 1
        let another = ProcessToken(pid: token.pid, pidVersion: Int32(bitPattern: words[7]), words: words)
        FakeWireproxyInstallation.stop(process, token: another, sender: AuditTokenSignalSender())
        #expect(process.isRunning)

        // Без токена — тоже без сигнала.
        FakeWireproxyInstallation.stop(process, token: nil, sender: AuditTokenSignalSender())
        #expect(process.isRunning)
    }

    @Test(.timeLimit(.minutes(1))) func theTokenOfTheLaunchedInstanceStopsIt() throws {
        let fake = try FakeWireproxyInstallation()
        // Срок жизни с запасом: без audit token заглушка завершится сама.
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 60000}}"#)
        let process = try fake.launch()
        let token = try SystemProcessInspector().token(forPID: process.processIdentifier).get()
        _ = try fake.waitForJournal(count: 1)

        FakeWireproxyInstallation.stop(process, token: token, sender: AuditTokenSignalSender())
        #expect(!process.isRunning)
        // Повторная остановка уже завершённого экземпляра сигнала никому не отправляет.
        FakeWireproxyInstallation.stop(process, token: token, sender: AuditTokenSignalSender())
    }
}
