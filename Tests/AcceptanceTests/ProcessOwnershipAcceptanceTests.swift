import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Приёмочные тесты принадлежности процесса (TR-007, SC-020) с заглушкой
/// `FakeWireproxy` и программой `CrashHarness`.
@Suite struct ProcessOwnershipAcceptanceTests {
    typealias Stand = AcceptanceStand

    /// Запускает `CrashHarness`: шаги 6 — 9 запуска с аварийным завершением на этапе.
    static func crash(at stage: String, _ stand: Stand) throws {
        let harness = Process()
        harness.executableURL = try FakeWireproxyInstallation.builtProductURL(named: "CrashHarness")
        harness.arguments = [stage, stand.directory.url.path, stand.fake.executableURL.path]
        harness.standardOutput = FileHandle.nullDevice
        harness.standardError = FileHandle.nullDevice
        try harness.run()
        harness.waitUntilExit()
        // Программа завершилась аварийно, а не вышла сама.
        #expect(harness.terminationReason == .uncaughtSignal)
        #expect(harness.terminationStatus == SIGKILL)
    }

    /// PID заглушки, которую запустила `CrashHarness`. Заглушка записывает
    /// вызов в журнал после чтения stdin, уже после аварийного завершения программы.
    static func survivor(_ stand: Stand) throws -> Int32 {
        try #require(try stand.fake.waitForJournal(count: 1).first { $0.mode == "run" }).pid
    }

    static func record(_ stand: Stand) -> InstanceRecordReadResult {
        InstanceRecordFileStore(directory: stand.directory).read()
    }

    // MARK: - Сбой на каждом этапе запуска

    @Test(arguments: ["before-record", "after-record", "after-exit"])
    func crashWithoutARunningProcessLeavesNothingToAdopt(stage: String) async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        try Self.crash(at: stage, stand)
        if stage == "after-record" { #expect(Self.record(stand) != .absent) }

        await stand.supervisor.recover()

        // Процесса нет: запись удалена, Start разрешён.
        #expect(await stand.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
        #expect(Self.record(stand) == .absent)
        #expect(await stand.supervisor.start() == .accepted)
        #expect(await stand.status.process == .running)
        _ = await stand.supervisor.stop()
    }

    @Test(arguments: ["after-launch", "after-running"])
    func crashWithARunningProcessIsRecovered(stage: String) async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        try Self.crash(at: stage, stand)
        let pid = try Self.survivor(stand)
        // Заглушка пережила сбой и больше не дочерний процесс.
        #expect(FakeWireproxyInstallation.processExists(pid))

        await stand.supervisor.recover()

        let status = await stand.status
        #expect(status.process == .running)
        #expect(status.managed?.token?.pid == pid)
        #expect(status.managed?.origin == .adopted)
        #expect(status.managed?.listeners == [.init(kind: .http, host: "127.0.0.1", port: 18088)])
        guard case .record(let record) = Self.record(stand) else {
            Issue.record("no instance record")
            return
        }
        #expect(record.state == .running && record.pid == pid)
        // Второй экземпляр не запускается.
        #expect(await stand.supervisor.start() == .rejected)
        #expect(try stand.runPIDs() == [pid])

        // Восстановленный процесс останавливается по токену.
        #expect(await stand.supervisor.stop() == .accepted)
        #expect(await stand.status.process == .stopped)
        #expect(!FakeWireproxyInstallation.processExists(pid))
        #expect(Self.record(stand) == .absent)
    }

    @Test func recoveredProcessThatEndsByItselfIsReportedWithinTwoSeconds() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        try Self.crash(at: "after-running", stand)
        let pid = try Self.survivor(stand)
        // Процесс жив и управляется: его токен фиксируется сейчас.
        let token = try TestProcessSignals.system.token(pid)
        await stand.supervisor.recover()
        #expect(await stand.status.process == .running)

        #expect(TestProcessSignals.system.send(.kill, to: token) == .delivered)
        let ended = Date()

        #expect(await stand.reaches(.failed(.unknown), in: .seconds(2)))
        #expect(Date().timeIntervalSince(ended) < 2)
        #expect(Self.record(stand) == .absent)
    }

    // MARK: - Повторное использование PID

    @Test func recordWithThePIDOfAnotherProcessDoesNotAdoptIt() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        // Посторонний процесс того же пользователя под PID из записи: версия PID и маркер другие.
        let other = try FakeWireproxyInstallation()
        // Срок жизни с запасом: если сигнал по токену не отправлен, заглушка завершится сама.
        try other.writeControl(#"{"run": {"exitAfterMilliseconds": 60000}}"#)
        let foreign = try other.launch(environment: ["WIREPROXY_MANAGER_TOKEN": "6F1B2C3D-0000-4000-8000-00000000BEEF"])
        let inspector = SystemProcessInspector()
        let token = try inspector.token(forPID: foreign.processIdentifier).get()
        defer { TestProcessSignals.system.terminate(token) }
        _ = try other.waitForJournal(count: 1)
        let stale = InstanceRecord.launching(
            bootSessionUUID: try #require(inspector.bootSessionUUID()), launchMarker: "6F1B2C3D-0000-4000-8000-00000000C0DE",
            executablePath: stand.fake.canonicalExecutablePath, listeners: [], proxies: []
        ).running(
            pid: foreign.processIdentifier, pidVersion: token.pidVersion &- 1,
            processStartTime: ProcessStartTime(seconds: 1_796_000_000, microseconds: 0))
        try InstanceRecordFileStore(directory: stand.directory).save(stale)

        await stand.supervisor.recover()

        // Версия PID иная: прежнего процесса нет. Постороннему процессу сигналов нет.
        #expect(await stand.status.process == .stopped)
        #expect(await stand.status.notice == nil)
        #expect(Self.record(stand) == .absent)
        #expect(FakeWireproxyInstallation.processExists(foreign.processIdentifier))
    }

    // MARK: - Вторая копия приложения и ошибка блокировки

    @Test func secondCopyOfTheApplicationExitsSilently() throws {
        let stand = try Stand()
        let first = FileInstanceLock.forApplication(directory: stand.directory)
        #expect(StartupDecision.evaluate(lock: first, lockFilePath: stand.directory.lockFileURL.path) == .proceed)

        let second = FileInstanceLock.forApplication(directory: stand.directory)
        let decision = StartupDecision.evaluate(lock: second, lockFilePath: stand.directory.lockFileURL.path)

        // Вторая копия завершается с кодом 0, без сообщения; продолжения запуска нет.
        #expect(decision == .exitSilently)
        #expect(decision.exitCode == 0 && decision.message == nil)
        var continued = false
        decision.whenProceeding { continued = true }
        #expect(!continued)
    }

    @Test func systemErrorOfTheSingleInstanceLockLeavesTheRunningProcessAlone() async throws {
        // Прежний процесс работает, а блокировку получить нельзя из-за системной ошибки (US1-53).
        let stand = try Stand()
        defer { stand.cleanUp() }
        try Self.crash(at: "after-running", stand)
        let pid = try Self.survivor(stand)
        let before = try Data(contentsOf: stand.recordURL)
        let lock = FileInstanceLock(directory: stand.directory) { _ in .failure(AppDirectoryFailure(systemErrorCode: EACCES)) }

        let decision = StartupDecision.evaluate(lock: lock, lockFilePath: stand.directory.lockFileURL.path)

        #expect(decision.exitCode == 1)
        #expect(
            decision.message.map(MessageCatalogue.text(for:))
                == "Wireproxy Manager cannot start: single-instance check failed. File: \(stand.directory.lockFileURL.path). Error: POSIX 13.")
        // Запуск не продолжается: запись не читается и не меняется, сигналов и нового процесса нет.
        var continued = false
        decision.whenProceeding { continued = true }
        #expect(!continued)
        #expect(try Data(contentsOf: stand.recordURL) == before)
        #expect(FakeWireproxyInstallation.processExists(pid))
        #expect(try stand.runPIDs() == [pid])
    }

    // MARK: - Настройки и выход

    @Test func changedSettingsDoNotTouchTheRunningProcess() async throws {
        // Расположение исполняемого файла и конфигурации изменено при работающем процессе (US1-34).
        let stand = try Stand()
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        let pid = try #require(await stand.status.managed?.token?.pid)
        let listeners = await stand.status.managed?.listeners

        stand.settings.set("/nonexistent/wireproxy", for: .binaryPath)
        stand.settings.set("/nonexistent/proxy.ini", for: .configPath)
        try? await Task.sleep(for: .milliseconds(100))

        #expect(await stand.status.process == .running)
        #expect(await stand.status.managed?.listeners == listeners)
        #expect(FakeWireproxyInstallation.processExists(pid))
        // Работающий процесс останавливается по своему токену, а не по новым настройкам.
        #expect(await stand.supervisor.stop() == .accepted)
        #expect(!FakeWireproxyInstallation.processExists(pid))
    }

    @Test func recoveredProcessKeepsItsAddressesAfterTheSettingsChanged() async throws {
        // Процесс взят под управление, а настройки с тех пор изменены (US1-35).
        let stand = try Stand()
        defer { stand.cleanUp() }
        try Self.crash(at: "after-running", stand)
        _ = try Self.survivor(stand)
        stand.settings.set("/nonexistent/proxy.ini", for: .configPath)

        await stand.supervisor.recover()

        #expect(await stand.status.managed?.listeners == [.init(kind: .http, host: "127.0.0.1", port: 18088)])
        _ = await stand.supervisor.stop()
    }

    @Test func quitDuringTheRestartLeavesNoInstance() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        _ = await stand.supervisor.start()
        let pid = try #require(await stand.status.managed?.token?.pid)
        // Подготовка перезапуска идёт: процесс проверки не завершается сам.
        try stand.fake.writeControl(#"{"check": {"hang": true}}"#)
        let restarting = Task { await stand.supervisor.restart() }
        #expect(await stand.eventually { ((try? stand.fake.journal().count) ?? 0) == 3 })
        let check = try #require(try stand.fake.journal().last)
        #expect(check.mode == "check")

        // Выход: процесс проверки завершён, новый экземпляр не запущен, прежний остановлен.
        #expect(await stand.supervisor.prepareToQuit(.user))
        _ = await restarting.value

        #expect(await stand.eventually { !FakeWireproxyInstallation.processExists(check.pid) })
        #expect(!FakeWireproxyInstallation.processExists(pid))
        #expect(try stand.fake.journal().map(\.mode) == ["check", "run", "check"])
        #expect(Self.record(stand) == .absent)
    }

    // MARK: - Состояние на настоящих часах (FR-020, SC-002, SC-013)

    /// Наблюдение за существованием процесса по монотонным часам. Начинается,
    /// пока процесс заведомо жив: первое подтверждение получено до возврата из
    /// `init`. Отметка времени берётся до обращения к системе, поэтому
    /// «последний раз жив» не позже настоящего завершения процесса, а
    /// интервал от неё до публикации состояния — верхняя граница задержки.
    final class ExistenceWatch: Sendable {
        private let lastAlive: Mutex<ContinuousClock.Instant>
        private let gone = Mutex(false)

        /// `nil`, если процесса уже нет: наблюдать нечего.
        init?(pid: Int32) {
            let started = ContinuousClock.now
            guard FakeWireproxyInstallation.processExists(pid) else { return nil }
            lastAlive = Mutex(started)
            Thread.detachNewThread { [self] in
                while true {
                    let asked = ContinuousClock.now
                    guard FakeWireproxyInstallation.processExists(pid) else { break }
                    lastAlive.withLock { $0 = asked }
                    usleep(500)
                }
                gone.withLock { $0 = true }
            }
        }

        /// Система подтвердила, что процесса больше нет.
        var isGone: Bool { gone.withLock { $0 } }
        /// Последняя отметка, после которой процесс ещё существовал.
        var lastConfirmedAlive: ContinuousClock.Instant { lastAlive.withLock { $0 } }
    }

    @Test func publishedStateFollowsTheActualOneWithinTwoSeconds() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        let limit = Duration.seconds(2)

        // Start: процесс работает — состояние `Running`.
        let started = ContinuousClock.now
        _ = await stand.supervisor.start()
        let pid = try #require(await stand.status.managed?.token?.pid)
        #expect(FakeWireproxyInstallation.processExists(pid))
        #expect(await stand.status.process == .running)
        #expect(try #require(stand.statuses.time(of: .running)) - started < limit)

        // Stop: процесса нет — состояние `Stopped`.
        let stopping = ContinuousClock.now
        _ = await stand.supervisor.stop()
        #expect(!FakeWireproxyInstallation.processExists(pid))
        #expect(await stand.status.process == .stopped)
        #expect(ContinuousClock.now - stopping < limit)

        // Завершение сигналом без команды приложения (SC-002). Наблюдение начато,
        // пока процесс жив; интервал — от последнего подтверждения его
        // существования до публикации `Failed`.
        _ = await stand.supervisor.start()
        let killedToken = try #require(await stand.status.managed?.token)
        let killed = killedToken.pid
        let killedWatch = try #require(ExistenceWatch(pid: killed))
        #expect(TestProcessSignals.system.send(.kill, to: killedToken) == .delivered)
        #expect(await stand.reaches(.failed(.signal(SIGKILL)), in: limit))
        #expect(await stand.eventually { killedWatch.isGone })
        let failedAt = try #require(stand.statuses.time(of: .failed(.signal(SIGKILL))))
        #expect(failedAt - killedWatch.lastConfirmedAlive < limit)

        // Завершение с кодом без команды приложения: тот же интервал.
        try stand.fake.writeControl(#"{"run": {"exitAfterMilliseconds": 1000, "exitCode": 5}}"#)
        _ = await stand.supervisor.start()
        // Третий запуск заглушки записан в её журнал: это PID процесса, который завершится сам.
        #expect(await stand.eventually { (try? stand.runPIDs().count) == 3 })
        let exited = try #require(try stand.runPIDs().last)
        let exitedWatch = try #require(ExistenceWatch(pid: exited))
        #expect(await stand.reaches(.failed(.exitCode(5)), in: .seconds(3)))
        #expect(await stand.eventually { exitedWatch.isGone })
        let publishedAt = try #require(stand.statuses.time(of: .failed(.exitCode(5))))
        #expect(publishedAt - exitedWatch.lastConfirmedAlive < limit)
        // После сбоя новый процесс сам не запускается.
        try? await Task.sleep(for: .milliseconds(300))
        #expect(try stand.runPIDs().count == 3)
        #expect(Self.record(stand) == .absent)
    }
}
