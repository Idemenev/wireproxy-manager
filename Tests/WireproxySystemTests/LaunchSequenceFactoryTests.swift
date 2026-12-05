import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Последовательность запуска из системных адаптеров: две команды Start подряд
/// (R-06, contracts/process-launch.md, «Предварительная проверка»).
@Suite struct LaunchSequenceFactoryTests {
    /// Порт loopback, который только что был свободен.
    static func freePort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(bound == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        try #require(named == 0)
        return UInt16(bigEndian: address.sin_port)
    }

    @Test func secondStartDoesNotRunAnotherCheckUntilTheFirstIsConfirmedGone() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"check": {"hang": true}}"#)
        // Процессы заглушки, оставшиеся после теста, — по пути её копии и audit token.
        defer { TestProcessSignals.system.terminateAll(startedFrom: fake.canonicalExecutablePath) }
        let temporary = try TemporaryDirectory()
        let directory = AppDirectory(url: temporary.url.appendingPathComponent("app", isDirectory: true))
        try directory.prepare()
        let store = InstanceRecordFileStore(directory: directory)
        let configURL = temporary.url.appendingPathComponent("proxy.ini")
        let config =
            "[Interface]\nPrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=\n\n"
            + "[Peer]\nPublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=\n\n"
            + "[http]\nBindAddress = 127.0.0.1:\(try Self.freePort())\n"
        try Data(config.utf8).write(to: configURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)

        // Система не даёт токен процесса проверки, поэтому завершить его сигналом нельзя.
        let inspector = FakeProcessInspector()
        inspector.setDefaultToken(.failure(.unavailable(systemErrorCode: nil)))
        let sender = FakeSignalSender()
        // Одна сборка на все команды Start, как у приложения.
        let factory = SystemLaunchSequenceFactory(
            recordStore: store, logStore: FakeLogStore(),
            preflight: SystemPreflightRunner(timeLimit: 0.7, inspector: inspector, sender: sender))
        func start(_ marker: String) -> LaunchSequence.Outcome {
            factory.sequence(marker: marker).start(
                binaryPath: fake.executableURL.path, configPath: configURL.path, output: DiscardingOutputConsumer()
            ) { _ in }
        }

        // Первый Start: проверка не завершилась вовремя, сигнал не отправлен, wireproxy не запущен.
        let first = start("6F1B2C3D-0000-4000-8000-00000000AA01")
        #expect(first == .refused(.configurationRefused(.configurationCheckTimedOut(configFile: FilePath(configURL.path)))))
        let check = try #require(try fake.journal().first)
        #expect(check.mode == "check")
        #expect(FakeWireproxyInstallation.processExists(check.pid))
        // Процесс проверки жив и зависает: его токен фиксируется сейчас.
        let hanging = try TestProcessSignals.system.token(check.pid)
        #expect(sender.sent.isEmpty)
        #expect(factory.isCheckPending)
        #expect(store.read() == .absent)

        // Второй Start: второй процесс проверки не запускается, wireproxy не запускается.
        let second = start("6F1B2C3D-0000-4000-8000-00000000AA02")
        #expect(second == .refused(.configurationRefused(.configurationCheckNotStarted(nil))))
        #expect(try fake.journal().count == 1)
        #expect(store.read() == .absent)
        #expect(sender.sent.isEmpty)

        // Завершение первой проверки подтверждено: следующий Start проходит.
        TestProcessSignals.system.terminate(hanging)
        let deadline = Date().addingTimeInterval(5)
        while factory.isCheckPending, Date() < deadline { usleep(10_000) }
        #expect(!factory.isCheckPending)
        try fake.writeControl("{}")
        guard case .launched(let process) = start("6F1B2C3D-0000-4000-8000-00000000AA03") else {
            Issue.record("the third start was not launched")
            return
        }
        #expect(try fake.journal().map(\.mode) == ["check", "check", "run"])
        #expect(process.identity.launchMarker == "6F1B2C3D-0000-4000-8000-00000000AA03")
        #expect(store.read() == .record(process.identity))
    }
}
