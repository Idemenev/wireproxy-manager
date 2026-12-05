import CryptoKit
import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Запуск процесса заглушки (R-06, R-07, FR-005, TR-003).
@Suite struct ProcessLauncherTests {
    /// Срок жизни заглушки с запасом: если сигнал по токену не отправлен, она завершится сама.
    static let lifetime = #"{"run": {"exitAfterMilliseconds": 60000}}"#

    static let config = Data("[Interface]\nPrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=\n".utf8)
    static let environment = [
        "WIREPROXY_MANAGER_TOKEN": "6F1B2C3D-0000-4000-8000-00000000D004",
        "WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-password",
    ]

    final class Terminations: Sendable {
        private let values = Mutex<[ProcessTermination]>([])
        func append(_ value: ProcessTermination) { values.withLock { $0.append(value) } }
        var all: [ProcessTermination] { values.withLock { $0 } }

        func wait(timeout: TimeInterval = 5) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while all.isEmpty, Date() < deadline { usleep(5000) }
            return !all.isEmpty
        }
    }

    static func request(_ fake: FakeWireproxyInstallation, input: Data = config, directory: String = NSHomeDirectory()) -> ProcessLaunchRequest {
        ProcessLaunchRequest(
            executablePath: fake.executableURL.path, arguments: ["-c", "/dev/stdin"], environment: environment,
            standardInput: input, workingDirectory: directory)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test func processGetsExactlyTheArgumentsInputAndEnvironmentOfTheRequest() throws {
        // Окружение теста процессу не передаётся ни в какой части.
        let hostile = [
            "DYLD_INSERT_LIBRARIES": "/usr/lib/libz.dylib", "GODEBUG": "netdns=go", "WIREPROXY_ADMIN": "1",
            "HTTP_PROXY": "http://127.0.0.1:9", "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(),
        ]
        var added: [String] = []
        for (name, value) in hostile where getenv(name) == nil {
            setenv(name, value, 0)
            added.append(name)
        }
        defer { added.forEach { unsetenv($0) } }
        for name in hostile.keys {
            #expect(getenv(name) != nil)
        }
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let terminations = Terminations()

        let launched = try FoundationProcessLauncher().launch(Self.request(fake), output: FakeOutputConsumer()) {
            terminations.append($0)
        }
        let launchedToken = try TestProcessSignals.system.token(launched.pid)
        defer { TestProcessSignals.system.terminate(launchedToken) }

        let entry = try #require(try fake.waitForJournal(count: 1).first)
        #expect(entry.pid == launched.pid)
        #expect(entry.mode == "run")
        #expect(entry.arguments == ["-c", "/dev/stdin"])
        #expect(entry.inputBytes == Self.config.count)
        #expect(entry.inputSHA256 == Self.sha256(Self.config))
        #expect(entry.environment == Self.environment)
        for name in hostile.keys {
            #expect(entry.environment[name] == nil)
        }
        #expect(launched.outputDiagnostic == nil)
        #expect(terminations.all.isEmpty)
    }

    @Test func largeInputReachesTheProcessCompletely() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let input = Data((0..<1_048_576).map { UInt8(truncatingIfNeeded: $0 &* 31) })

        let launched = try FoundationProcessLauncher().launch(Self.request(fake, input: input), output: FakeOutputConsumer()) { _ in }
        let launchedToken = try TestProcessSignals.system.token(launched.pid)
        defer { TestProcessSignals.system.terminate(launchedToken) }

        let entry = try #require(try fake.waitForJournal(count: 1).first)
        #expect(entry.inputBytes == input.count)
        #expect(entry.inputSHA256 == Self.sha256(input))
    }

    @Test func processRunsInTheRequestedWorkingDirectory() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let directory = try TemporaryDirectory(prefix: "wpm-cwd")

        let launched = try FoundationProcessLauncher().launch(
            Self.request(fake, directory: directory.url.path), output: FakeOutputConsumer()) { _ in }
        let launchedToken = try TestProcessSignals.system.token(launched.pid)
        defer { TestProcessSignals.system.terminate(launchedToken) }
        _ = try fake.waitForJournal(count: 1)

        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        #expect(proc_pidinfo(launched.pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size)
        let current = withUnsafeBytes(of: info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        #expect(current == SystemProcessInspector.canonicalPath(of: directory.url.path))
    }

    /// Конец вывода сообщается после завершения процесса, но причина его не ждёт
    /// (после третьего ревью US3, замечание 2): прежний порядок «конец вывода
    /// раньше причины» больше не требуется.
    @Test func outputAndExitCodeArriveAndTheOutputEnds() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"stderrLines": ["listening", "token wpm-test-secret-77bb"], "exitAfterMilliseconds": 200, "exitCode": 3}}"#)
        let consumer = FakeOutputConsumer()
        let terminations = Terminations()

        let launched = try FoundationProcessLauncher().launch(Self.request(fake), output: consumer) { termination in
            terminations.append(termination)
        }
        // Заглушка завершается сама; сигнал — только если она ещё жива и её токен получен.
        let launchedToken = try? TestProcessSignals.system.token(launched.pid)
        defer { if let launchedToken { TestProcessSignals.system.terminate(launchedToken) } }

        try #require(terminations.wait())
        let deadline = Date().addingTimeInterval(3)
        while !consumer.ended, Date() < deadline { usleep(5_000) }
        #expect(terminations.all == [.exited(code: 3)])
        #expect(consumer.ended)
        // Вывод процесса передан без изменений, включая строку с искусственным секретом.
        #expect(consumer.datagrams.map { String(decoding: $0, as: UTF8.self) } == ["listening\n", "token wpm-test-secret-77bb\n"])
    }

    /// Потребитель вывода, обработка которого задержана: так выглядит медленная запись лога.
    final class DelayedConsumer: OutputConsumer {
        private let released = DispatchSemaphore(value: 0)
        private let state = Mutex<(datagrams: [String], ended: Bool)>(([], false))

        func consume(datagram: UnsafeRawBufferPointer) {
            released.wait()
            released.signal()
            let text = String(decoding: datagram, as: UTF8.self)
            state.withLock { $0.datagrams.append(text) }
        }

        func outputEnded() { state.withLock { $0.ended = true } }

        func release() { released.signal() }
        var datagrams: [String] { state.withLock { $0.datagrams } }
        var ended: Bool { state.withLock { $0.ended } }
    }

    /// Регрессия после третьего ревью US3 (замечание 2): причина завершения
    /// сообщалась только после того, как читатель вывода дочитал очередь, а он
    /// стоял за задержанным потребителем. Теперь причина приходит сразу, а
    /// читатель дочитывает очередь и заканчивает работу после этого.
    @Test func terminationIsReportedWithoutWaitingForADelayedOutputConsumer() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"stderrLines": ["listening", "panic: synthetic"], "exitAfterMilliseconds": 200, "exitCode": 3}}"#)
        let consumer = DelayedConsumer()
        let terminations = Terminations()
        defer { consumer.release() }

        let launched = try FoundationProcessLauncher().launch(Self.request(fake), output: consumer) { terminations.append($0) }
        // Заглушка завершается сама; сигнал — только если она ещё жива и её токен получен.
        let launchedToken = try? TestProcessSignals.system.token(launched.pid)
        defer { if let launchedToken { TestProcessSignals.system.terminate(launchedToken) } }

        // Потребитель всё ещё задержан, а причина уже сообщена.
        #expect(terminations.wait(timeout: 3))
        #expect(terminations.all == [.exited(code: 3)])
        #expect(!consumer.ended)

        // Задержка снята: весь вывод получен, конец вывода сообщён.
        consumer.release()
        let deadline = Date().addingTimeInterval(3)
        while !consumer.ended, Date() < deadline { usleep(5_000) }
        #expect(consumer.ended)
        #expect(consumer.datagrams == ["listening\n", "panic: synthetic\n"])
    }

    @Test func terminationBySignalIsReportedWithItsNumber() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 100, "raiseSignal": 15}}"#)
        let terminations = Terminations()

        let launched = try FoundationProcessLauncher().launch(Self.request(fake), output: FakeOutputConsumer()) {
            terminations.append($0)
        }
        // Заглушка завершается сама; сигнал — только если она ещё жива и её токен получен.
        let launchedToken = try? TestProcessSignals.system.token(launched.pid)
        defer { if let launchedToken { TestProcessSignals.system.terminate(launchedToken) } }

        try #require(terminations.wait())
        #expect(terminations.all == [.signaled(signal: SIGTERM)])
    }

    @Test func interruptByTokenStopsTheLaunchedProcessWithCodeZero() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let terminations = Terminations()
        let launched = try FoundationProcessLauncher().launch(Self.request(fake), output: FakeOutputConsumer()) {
            terminations.append($0)
        }
        let launchedToken = try TestProcessSignals.system.token(launched.pid)
        defer { TestProcessSignals.system.terminate(launchedToken) }
        _ = try fake.waitForJournal(count: 1)
        let token = try SystemProcessInspector().token(forPID: launched.pid).get()

        #expect(AuditTokenSignalSender().send(.interrupt, to: token) == .delivered)

        try #require(terminations.wait())
        #expect(terminations.all == [.exited(code: 0)])
    }

    @Test func launchFailureIsReportedWithoutStartingAnything() throws {
        let fake = try FakeWireproxyInstallation()
        var request = Self.request(fake)
        request.executablePath = fake.directory.url.appendingPathComponent("missing-wireproxy").path
        let consumer = FakeOutputConsumer()
        let terminations = Terminations()

        #expect(throws: ProcessLaunchFailure.self) {
            _ = try FoundationProcessLauncher().launch(request, output: consumer) { terminations.append($0) }
        }
        do {
            _ = try FoundationProcessLauncher().launch(request, output: consumer) { terminations.append($0) }
        } catch {
            // Из ошибки запуска остаются только категория и код.
            #expect(error.error != nil)
        }
        usleep(100_000)
        #expect(terminations.all.isEmpty)
        #expect(!consumer.ended)
        #expect(try fake.journal().isEmpty)
    }

    @Test func executableFileIsNotChangedByTheLaunch() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        func fingerprint() throws -> [String] {
            let attributes = try FileManager.default.attributesOfItem(atPath: fake.executableURL.path)
            return [
                Self.sha256(try Data(contentsOf: fake.executableURL)), "\(attributes[.posixPermissions] ?? "")",
                "\(attributes[.modificationDate] ?? "")", "\(attributes[.size] ?? "")",
            ]
        }
        let before = try fingerprint()

        let launched = try FoundationProcessLauncher().launch(Self.request(fake), output: FakeOutputConsumer()) { _ in }
        let launchedToken = try TestProcessSignals.system.token(launched.pid)
        _ = try fake.waitForJournal(count: 1)
        TestProcessSignals.system.terminate(launchedToken)

        #expect(try fingerprint() == before)
    }
}
