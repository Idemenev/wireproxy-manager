import CryptoKit
import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Предварительная проверка `wireproxy -n -c /dev/stdin` с заглушкой (R-06,
/// contracts/process-launch.md, «Предварительная проверка»).
@Suite struct PreflightRunnerTests {
    static let snapshot = Data("[Interface]\nPrivateKey = $WIREPROXY_MANAGER_PRIVATE_KEY\n\n[http]\nBindAddress = 127.0.0.1:18088\n".utf8)
    static let environment = [
        "WIREPROXY_MANAGER_PRIVATE_KEY": "d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=",
        "WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-password",
    ]
    static let secret = "wpm-test-secret-77aa"

    static func request(_ fake: FakeWireproxyInstallation) -> PreflightRequest {
        PreflightRequest(
            executablePath: fake.executableURL.path, snapshot: snapshot, environment: environment,
            workingDirectory: NSHomeDirectory())
    }

    /// Содержимое, права и время изменения файла.
    static func fingerprint(_ url: URL) throws -> [String] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return [
            try Data(contentsOf: url).base64EncodedString(), "\(attributes[.posixPermissions] ?? "")",
            "\(attributes[.modificationDate] ?? "")",
        ]
    }

    @Test func configOKWithCodeZeroIsAccepted() throws {
        let fake = try FakeWireproxyInstallation()
        let before = try Self.fingerprint(fake.executableURL)

        #expect(SystemPreflightRunner().run(Self.request(fake)) == .accepted)

        let entries = try fake.journal()
        #expect(entries.count == 1)
        // Аргументы — ровно `-n -c /dev/stdin`; снимок приходит через stdin.
        #expect(entries.first?.arguments == ["-n", "-c", "/dev/stdin"])
        #expect(entries.first?.mode == "check")
        #expect(entries.first?.inputSHA256 == SHA256.hash(data: Self.snapshot).map { String(format: "%02x", $0) }.joined())
        #expect(entries.first?.inputBytes == Self.snapshot.count)
        // Окружение — только переданное: из окружения теста процесс не получил ничего.
        #expect(entries.first?.environment == Self.environment)
        // Исполняемый файл не изменён (FR-005).
        #expect(try Self.fingerprint(fake.executableURL) == before)
        #expect(SystemPreflightRunner.timeLimit == 10)
    }

    @Test(arguments: [
        (#"{"check": {"output": "Config OK\nwarning: wpm-test-secret-77aa\n"}}"#, ProcessExitCause.exitCode(0)),
        (#"{"check": {"output": "Config OK\n\n"}}"#, .exitCode(0)),
        (#"{"check": {"output": " Config OK\n"}}"#, .exitCode(0)),
        (#"{"check": {"output": "config ok\n"}}"#, .exitCode(0)),
        (#"{"check": {"output": "Config OK wpm-test-secret-77aa\n"}}"#, .exitCode(0)),
        (#"{"check": {"output": ""}}"#, .exitCode(0)),
        (#"{"check": {"output": "invalid configuration: wpm-test-secret-77aa\n", "exitCode": 1}}"#, .exitCode(1)),
        (#"{"check": {"exitCode": 3}}"#, .exitCode(3)),
    ])
    func anyOtherOutputOrCodeIsRejected(control: String, cause: ProcessExitCause) throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(control)

        let result = SystemPreflightRunner().run(Self.request(fake))

        #expect(result == .rejected(cause))
        // Текст заглушки с искусственным секретом не попадает ни в итог, ни в сообщение.
        let message = result.refusalMessage(configPath: "/Users/tester/proxy.ini", executablePath: fake.executableURL.path)
        #expect(!"\(result)".contains(Self.secret))
        #expect(message.map { MessageCatalogue.text(for: $0).contains(Self.secret) } == false)
    }

    @Test func outputWithoutATrailingNewlineIsAccepted() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"check": {"output": "Config OK"}}"#)
        #expect(SystemPreflightRunner().run(Self.request(fake)) == .accepted)
    }

    @Test func terminationBySignalIsRejectedWithTheSignalNumber() throws {
        // Программа, которая завершает себя сигналом; аргументы она не читает.
        let directory = try TemporaryDirectory()
        let script = directory.url.appendingPathComponent("wpm-test-signal")
        try Data("#!/bin/sh\nkill -SEGV $$\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let request = PreflightRequest(
            executablePath: script.path, snapshot: Self.snapshot, environment: [:], workingDirectory: NSHomeDirectory())

        #expect(SystemPreflightRunner().run(request) == .rejected(.signal(SIGSEGV)))
    }

    @Test func largeOutputIsReadToTheEndAndDoesNotStopTheProcess() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"check": {"outputBytes": 4000000}}"#)
        let started = Date()

        // Вывод намного больше буфера канала: процесс дописывает его и завершается сам.
        let result = SystemPreflightRunner().run(Self.request(fake))

        #expect(result == .rejected(.exitCode(0)))
        #expect(Date().timeIntervalSince(started) < 8)
    }

    @Test func hangingProcessIsKilledAfterTheTimeLimit() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(#"{"check": {"hang": true, "output": "starting wpm-test-secret-77aa\n"}}"#)
        let runner = SystemPreflightRunner(timeLimit: 1.5)
        let started = Date()
        let finished = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: PreflightResult?
        let request = Self.request(fake)
        Thread.detachNewThread {
            result = runner.run(request)
            finished.signal()
        }

        // Пока процесс проверки работает: у него отдельный канал вывода, а не пара сокетов.
        let entry = try #require(try fake.waitForJournal(count: 1).first)
        // Запись в журнале видна чуть раньше, чем заглушка закрывает его файл:
        // перечень дескрипторов читается, пока в нём не останутся только её каналы.
        var listed: ArraySlice<proc_fdinfo> = []
        let settled = Date().addingTimeInterval(1)
        repeat {
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 64)
            let bytes = proc_pidinfo(
                entry.pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * MemoryLayout<proc_fdinfo>.size))
            listed = descriptors.prefix(max(0, Int(bytes)) / MemoryLayout<proc_fdinfo>.size)
            if listed.count == 3 { break }
            usleep(5000)
        } while Date() < settled
        #expect(listed.map(\.proc_fd).sorted() == [0, 1, 2])
        #expect(listed.allSatisfy { $0.proc_fdtype == UInt32(PROX_FDTYPE_PIPE) })
        #expect(FakeWireproxyInstallation.processExists(entry.pid))

        #expect(finished.wait(timeout: .now() + 10) == .success)
        let elapsed = Date().timeIntervalSince(started)
        #expect(result == .timedOut)
        #expect(elapsed >= 1.4 && elapsed < 6)
        // Процесс завершён, а не оставлен.
        let deadline = Date().addingTimeInterval(3)
        while FakeWireproxyInstallation.processExists(entry.pid), Date() < deadline { usleep(10_000) }
        #expect(!FakeWireproxyInstallation.processExists(entry.pid))
        TestProcessSignals.system.terminateAll(startedFrom: fake.canonicalExecutablePath)
    }

    @Test func processThatCannotBeStartedIsReportedWithTheSystemError() throws {
        let directory = try TemporaryDirectory()
        let missing = PreflightRequest(
            executablePath: directory.url.appendingPathComponent("wireproxy").path, snapshot: Self.snapshot,
            environment: [:], workingDirectory: NSHomeDirectory())
        let plain = directory.url.appendingPathComponent("not-executable")
        try Data("wpm-test".utf8).write(to: plain)
        var notExecutable = missing
        notExecutable.executablePath = plain.path

        for request in [missing, notExecutable] {
            guard case .notStarted(let error) = SystemPreflightRunner().run(request) else {
                Issue.record("the process was reported as started: \(request.executablePath)")
                continue
            }
            #expect(error != nil)
            #expect(error?.code != 0)
        }
    }

    // MARK: - Контроль над процессом проверки после истечения времени

    static let hanging = #"{"check": {"hang": true}}"#

    /// Завершает все процессы заглушки, оставшиеся после теста: по пути её
    /// копии и audit token, без сигнала по PID из журнала.
    static func cleanUp(_ fake: FakeWireproxyInstallation) {
        TestProcessSignals.system.terminateAll(startedFrom: fake.canonicalExecutablePath)
    }

    static func waitUntilIdle(_ runner: SystemPreflightRunner, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while runner.isBusy, Date() < deadline { usleep(10_000) }
        return !runner.isBusy
    }

    @Test func withoutATokenNoSignalIsSentAndTheNextCheckWaits() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.hanging)
        defer { Self.cleanUp(fake) }
        // Система не дала токен процесса проверки: сведения недоступны.
        let inspector = FakeProcessInspector()
        inspector.setDefaultToken(.failure(.unavailable(systemErrorCode: nil)))
        let sender = FakeSignalSender()
        let runner = SystemPreflightRunner(timeLimit: 0.7, inspector: inspector, sender: sender)

        #expect(runner.run(Self.request(fake)) == .timedOut)

        let entry = try #require(try fake.journal().first)
        // Процесс проверки жив и зависает: его токен фиксируется сейчас.
        let hanging = try TestProcessSignals.system.token(entry.pid)
        // Без токена сигнал не отправляется: процесс работает и остаётся под наблюдением.
        #expect(inspector.tokenCalls == [entry.pid])
        #expect(sender.sent.isEmpty)
        #expect(FakeWireproxyInstallation.processExists(entry.pid))
        #expect(runner.isBusy)
        // Пока его завершение не подтверждено, новая проверка не запускается.
        #expect(runner.run(Self.request(fake)) == .notStarted(nil))
        #expect(try fake.journal().count == 1)

        // Процесс завершился: проверка снова доступна.
        TestProcessSignals.system.terminate(hanging)
        #expect(Self.waitUntilIdle(runner))
        try fake.writeControl("{}")
        #expect(runner.run(Self.request(fake)) == .accepted)
        #expect(!runner.isBusy)
    }

    @Test func refusedSignalLeavesTheProcessUnderObservation() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.hanging)
        defer { Self.cleanUp(fake) }
        let sender = FakeSignalSender()
        sender.setOutcome(.failed(systemErrorCode: EPERM), for: .kill)
        let runner = SystemPreflightRunner(timeLimit: 0.7, sender: sender)

        #expect(runner.run(Self.request(fake)) == .timedOut)

        let entry = try #require(try fake.journal().first)
        // Сигнал адресован токеном именно этого процесса, и отправлен один раз.
        #expect(sender.sent.map(\.signal) == [.kill])
        #expect(sender.sent.first?.token.pid == entry.pid)
        #expect(sender.sent.first?.token.words.count == 8)
        // Сигнал не доставлен: процесс работает, новая проверка не запускается.
        #expect(FakeWireproxyInstallation.processExists(entry.pid))
        #expect(runner.isBusy)
        #expect(runner.run(Self.request(fake)) == .notStarted(nil))
        #expect(try fake.journal().count == 1)
        #expect(sender.sent.count == 1)
    }

    @Test func killedProcessIsConfirmedGoneBeforeTheNextCheck() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.hanging)
        defer { Self.cleanUp(fake) }
        let runner = SystemPreflightRunner(timeLimit: 0.7)

        #expect(runner.run(Self.request(fake)) == .timedOut)
        // Завершение подтверждено: проверка не занята и запускается снова.
        #expect(!runner.isBusy)
        try fake.writeControl("{}")
        #expect(runner.run(Self.request(fake)) == .accepted)
        #expect(try fake.journal().count == 2)
    }

    @Test func cancelEndsTheRunningCheckByItsToken() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.hanging)
        defer { Self.cleanUp(fake) }
        let runner = SystemPreflightRunner()
        let request = Self.request(fake)
        let finished = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: PreflightResult?
        let started = Date()
        Thread.detachNewThread {
            result = runner.run(request)
            finished.signal()
        }
        let entry = try #require(try fake.waitForJournal(count: 1).first)
        // Токен процесса проверки получен сразу после запуска.
        let deadline = Date().addingTimeInterval(2)
        while !runner.isBusy, Date() < deadline { usleep(5000) }
        usleep(100_000)

        // Выход из приложения отменяет ожидающий запуск: проверка завершается, не дожидаясь предела времени.
        runner.cancel()

        #expect(finished.wait(timeout: .now() + 5) == .success)
        #expect(Date().timeIntervalSince(started) < 6)
        #expect(result == .rejected(.signal(SIGKILL)))
        #expect(!FakeWireproxyInstallation.processExists(entry.pid))
        #expect(!runner.isBusy)
        // Отмена без идущей проверки ничего не делает.
        runner.cancel()
        try fake.writeControl("{}")
        #expect(runner.run(request) == .accepted)
    }

    /// Источник сведений, у которого чтение токена можно приостановить.
    struct PausingInspector: ProcessInspector {
        let inner = SystemProcessInspector()
        let tokenRead: Pause

        func token(forPID pid: Int32) -> Result<ProcessToken, ProcessLookupFailure> {
            tokenRead.hit()
            return inner.token(forPID: pid)
        }
        func traits(forPID pid: Int32) -> Result<ProcessTraits, ProcessLookupFailure> { inner.traits(forPID: pid) }
        func processIDs(executablePath: String) -> Result<[Int32], ProcessLookupFailure> {
            inner.processIDs(executablePath: executablePath)
        }
        func bootSessionUUID() -> String? { inner.bootSessionUUID() }
    }

    @Test func cancelledBeforeTheStartLaunchesNoCheckProcess() throws {
        let fake = try FakeWireproxyInstallation()
        defer { Self.cleanUp(fake) }
        let runner = SystemPreflightRunner()

        // Запуск отменён до начала проверки: её процесс не запускается.
        #expect(runner.run(Self.request(fake), isCancelled: { true }) == .notStarted(nil))

        #expect(try fake.journal().isEmpty)
        #expect(!runner.isBusy)
        #expect(runner.run(Self.request(fake)) == .accepted)
    }

    @Test func cancellationThatArrivesBeforeTheTokenIsKnownEndsTheCheck() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.hanging)
        defer { Self.cleanUp(fake) }
        let tokenRead = Pause()
        tokenRead.arm()
        // Сигналы записываются и отправляются настоящим способом — по токену.
        let sender = FakeSignalSender()
        sender.onSend { sent in _ = AuditTokenSignalSender().send(sent.signal, to: sent.token) }
        let runner = SystemPreflightRunner(timeLimit: 4, inspector: PausingInspector(tokenRead: tokenRead), sender: sender)
        let request = Self.request(fake)
        let cancelled = Flag()
        let finished = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: PreflightResult?
        Thread.detachNewThread {
            result = runner.run(request, isCancelled: { cancelled.isSet })
            finished.signal()
        }
        // Процесс проверки запущен, его токен ещё не получен.
        let deadline = Date().addingTimeInterval(2)
        while !tokenRead.isEntered, Date() < deadline { usleep(5000) }
        #expect(tokenRead.isEntered)

        // Выход: отмена выставлена, но разовая отмена без токена сигнал не отправляет.
        cancelled.set()
        runner.cancel()
        #expect(sender.sent.isEmpty)
        tokenRead.release()

        // Токен получен — проверка завершена сразу, а не по пределу времени.
        #expect(finished.wait(timeout: .now() + 2) == .success)
        #expect(result == .rejected(.signal(SIGKILL)))
        #expect(sender.sent.map(\.signal) == [.kill])
        let pid = try #require(sender.sent.first?.token.pid)
        #expect(!FakeWireproxyInstallation.processExists(pid))
        #expect(!runner.isBusy)
    }

    // MARK: - Объём сохраняемого вывода

    static func summary(of chunks: [[UInt8]]) -> SystemPreflightRunner.OutputSummary {
        var summary = SystemPreflightRunner.OutputSummary()
        for chunk in chunks { chunk.withUnsafeBytes { summary.append($0) } }
        return summary
    }

    @Test func onlyTheFirstBytesOfTheOutputAreKept() {
        // 4 МиБ вывода: в памяти остаются первые 64 байта и счётчик объёма.
        let chunk = [UInt8](repeating: 0x78, count: 65_536)
        let large = Self.summary(of: Array(repeating: chunk, count: 64))

        #expect(SystemPreflightRunner.OutputSummary.keptBytes == 64)
        #expect(large.total == 4_194_304)
        #expect(large.head.count == 64)
        #expect(large.head.capacity <= 128)
        #expect(!large.isConfigOK)

        // Граница: ровно 64 байта, затем ещё; части разного размера.
        let exact = Self.summary(of: [[UInt8](repeating: 0x61, count: 64)])
        #expect(exact.head.count == 64 && exact.total == 64)
        let split = Self.summary(of: [[UInt8](repeating: 0x61, count: 60), [UInt8](repeating: 0x62, count: 10), [0x63]])
        #expect(split.head == [UInt8](repeating: 0x61, count: 60) + [UInt8](repeating: 0x62, count: 4))
        #expect(split.total == 71)
    }

    @Test func acceptanceLooksAtTheWholeOutputThroughItsBeginningAndVolume() {
        #expect(Self.summary(of: [Array("Config OK\n".utf8)]).isConfigOK)
        #expect(Self.summary(of: [Array("Config OK".utf8)]).isConfigOK)
        #expect(Self.summary(of: [Array("Conf".utf8), Array("ig OK".utf8), Array("\n".utf8)]).isConfigOK)
        #expect(!Self.summary(of: []).isConfigOK)
        #expect(!Self.summary(of: [Array("Config OK\n".utf8), Array("more\n".utf8)]).isConfigOK)
        // Лишний вывод за пределами сохраняемого начала тоже означает отказ.
        #expect(!Self.summary(of: [Array("Config OK\n".utf8), [UInt8](repeating: 0x0A, count: 100)]).isConfigOK)
    }
}
