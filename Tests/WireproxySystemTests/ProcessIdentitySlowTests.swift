import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Настоящее повторное использование PID (R-08, R-23, TR-007): сигнал со старым
/// токеном не доходит до постороннего процесса, занявшего тот же PID.
///
/// Тест создаёт порядка ста тысяч процессов и идёт около двух минут, поэтому
/// выполняется только при `WPM_SLOW_TESTS=1`. Обязателен перед приёмкой.
@Suite struct ProcessIdentitySlowTests {
    /// Запускает программу и возвращает её PID.
    static func spawn(_ path: String, _ arguments: [String]) -> Int32? {
        var pid: Int32 = 0
        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }
        return posix_spawn(&pid, path, nil, nil, argv, nil) == 0 ? pid : nil
    }

    static func reap(_ pid: Int32) {
        var status: Int32 = 0
        waitpid(pid, &status, 0)
    }

    /// Создаёт процессы, пока очередной не получит `target`. Возвращает PID
    /// удерживающего процесса `sleep` либо `nil`, если PID не достался.
    static func occupy(pid target: Int32, attempts: Int) -> Int32? {
        for _ in 0..<attempts {
            // Вблизи цели запускается долгоживущий процесс: он и должен занять PID.
            guard let probe = spawn("/usr/bin/true", []) else { return nil }
            reap(probe)
            let distance = target - probe
            guard (1...48).contains(distance) else { continue }
            for _ in 0..<64 {
                guard let holder = spawn("/bin/sleep", ["120"]) else { return nil }
                if holder == target { return holder }
                // Сигнал по PID здесь безопасен: `holder` — непожатый дочерний
                // процесс теста (`posix_spawn` без `Process`), его PID занят до `waitpid`.
                kill(holder, SIGKILL)
                reap(holder)
                if holder > target { break }
            }
        }
        return nil
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WPM_SLOW_TESTS"] == "1"), .timeLimit(.minutes(15)))
    func staleTokenDoesNotReachAnotherProcessUnderTheSamePID() throws {
        let inspector = SystemProcessInspector()
        let sender = AuditTokenSignalSender()

        // Экземпляр, которым приложение управляло: токен получен, процесс завершён.
        let fake = try FakeWireproxyInstallation()
        // Срок жизни с запасом: если сигнал по токену не отправлен, заглушка завершится сама.
        try fake.writeControl(#"{"run": {"exitAfterMilliseconds": 60000}}"#)
        let marker = "6F1B2C3D-0000-4000-8000-00000000C003"
        let process = try fake.launch(environment: [OwnershipVerifier.markerVariable: marker])
        let pid = process.processIdentifier
        // Токен — сразу после запуска, уборка — до операций, которые могут не удаться.
        let staleToken = try TestProcessSignals.system.token(pid)
        defer { TestProcessSignals.system.terminate(staleToken) }
        _ = try fake.waitForJournal(count: 1)
        let traits = try inspector.traits(forPID: pid).get()
        let record = InstanceRecord.launching(
            bootSessionUUID: try #require(inspector.bootSessionUUID()), launchMarker: marker,
            executablePath: fake.canonicalExecutablePath, listeners: [], proxies: []
        ).running(pid: pid, pidVersion: staleToken.pidVersion, processStartTime: traits.startTime)
        TestProcessSignals.system.terminate(staleToken)
        process.waitUntilExit()

        // Посторонний процесс под тем же PID.
        let holder = try #require(Self.occupy(pid: pid, attempts: 400_000), "the PID was not reused")
        defer {
            // Непожатый дочерний процесс теста: PID занят до `waitpid` ниже.
            kill(holder, SIGKILL)
            Self.reap(holder)
        }
        let currentToken = try inspector.token(forPID: pid).get()
        #expect(currentToken.pid == pid)
        #expect(currentToken.pidVersion != staleToken.pidVersion)

        // Сигналы со старым токеном отклонены, посторонний процесс работает.
        #expect(sender.send(.interrupt, to: staleToken) == .noSuchProcess)
        #expect(sender.send(.kill, to: staleToken) == .noSuchProcess)
        usleep(300_000)
        #expect(FakeWireproxyInstallation.processExists(holder))
        #expect(try inspector.token(forPID: pid).get() == currentToken)

        // Проверка принадлежности: под записанным PID другой экземпляр — «отсутствует».
        #expect(OwnershipVerifier(inspector: inspector, currentUserID: getuid()).check(record) == .absent)
    }
}
