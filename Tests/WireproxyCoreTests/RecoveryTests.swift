import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Восстановление управления при запуске приложения (R-08, FR-013, FR-067).
@Suite struct RecoveryTests {
    typealias Harness = SupervisorHarness

    static let marker = "6F1B2C3D-0000-4000-8000-0000000000AA"
    static let pid: Int32 = 4242
    static let start = ProcessStartTime(seconds: 1_796_040_001, microseconds: 500_000)
    static let token = Harness.token(pid)
    /// Адреса работающего экземпляра отличаются от адресов текущей конфигурации.
    static let launching = InstanceRecord.launching(
        bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: marker, executablePath: Harness.binary,
        listeners: [.init(kind: .http, host: "127.0.0.1", port: 28088), .init(kind: .socks5, host: "127.0.0.1", port: 21080)],
        proxies: [
            .init(
                kind: .http, host: "127.0.0.1", port: 28088, usernameVariable: "WIREPROXY_MANAGER_HTTP_USERNAME_1",
                passwordVariable: "WIREPROXY_MANAGER_HTTP_PASSWORD_1"),
            .init(kind: .socks5, host: "127.0.0.1", port: 21080, usernameVariable: nil, passwordVariable: nil),
        ])
    static let running = launching.running(pid: pid, pidVersion: token.pidVersion, processStartTime: start)

    /// Прежний процесс работает и отвечает как свой.
    static func processIsRunning(_ h: Harness, marker: String? = marker) {
        var environment = ["WIREPROXY_MANAGER_HTTP_USERNAME_1": "wpm-test-user", "WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-password"]
        environment["WIREPROXY_MANAGER_TOKEN"] = marker
        h.inspector.setTokens([.success(token)], forPID: pid)
        h.inspector.setTraits(
            [.success(ProcessTraits(environment: environment, executablePath: Harness.binary, userID: Harness.user, startTime: start))],
            forPID: pid)
        h.inspector.setCandidates(.success([pid]))
    }

    // MARK: - Пять этапов сбоя приложения (таблица R-08)

    @Test func crashBeforeTheRecordWasSavedLeavesNothing() async {
        // Контрольный случай: файла записи нет, прежнего процесса нет — Start разрешён.
        let h = Harness()
        await h.supervisor.recover()
        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
        #expect(h.exitWatcher.watched.isEmpty)

        #expect(await h.supervisor.start() == .accepted)
        #expect(await h.status.process == .running)
        #expect(h.launcher.launches.count == 1)
    }

    @Test func crashAfterTheRecordAndBeforeTheLaunchRemovesTheRecord() async {
        // Запись `launching`, процесса нет: поиск по маркеру никого не находит.
        let h = Harness()
        h.store.setContent(.record(Self.launching))

        await h.supervisor.recover()

        #expect(h.store.content == .absent)
        #expect(await h.status.process == .stopped)
        #expect(await h.status.notice == nil)
        #expect(h.sender.sent.isEmpty)
        #expect(await h.supervisor.start() == .accepted)
        #expect(await h.status.process == .running)
    }

    @Test func crashAfterTheLaunchFindsTheProcessByItsMarker() async {
        // Запись `launching`, процесс работает: найден по маркеру, подтверждён, взят под управление.
        let h = Harness()
        h.store.setContent(.record(Self.launching))
        Self.processIsRunning(h)

        await h.supervisor.recover()

        let status = await h.status
        #expect(status.process == .running)
        #expect(status.managed?.token == Self.token)
        #expect(status.managed?.origin == .adopted)
        #expect(status.managed?.identity == Self.running)
        // Запись дополнена, подписка на завершение создана, нового процесса нет.
        #expect(h.store.content == .record(Self.running))
        #expect(h.exitWatcher.active == [Self.pid])
        #expect(h.launcher.launches.isEmpty)
        #expect(h.sender.sent.isEmpty)
    }

    @Test func crashAfterTheRecordWasCompletedAdoptsTheProcessByItsPID() async {
        let h = Harness()
        h.store.setContent(.record(Self.running))
        Self.processIsRunning(h)

        await h.supervisor.recover()

        let status = await h.status
        #expect(status.process == .running)
        #expect(status.notice == nil)
        let managed = status.managed
        #expect(managed?.token == Self.token)
        #expect(managed?.origin == .adopted)
        #expect(managed?.startedAt == Date(timeIntervalSince1970: 1_796_040_001.5))
        // Адреса — из записи, а не из текущей конфигурации (FR-067).
        #expect(managed?.listeners == Self.running.listeners)
        #expect(managed?.proxies.map(\.port) == [28088, 21080])
        #expect(managed?.proxies.map(\.credentialVariables?.password) == ["WIREPROXY_MANAGER_HTTP_PASSWORD_1", nil])
        // Вывод восстановленного процесса недоступен до его перезапуска (FR-070).
        #expect(managed?.output == .unavailableUntilRestart)
        #expect(h.exitWatcher.watched == [Self.pid])
        #expect(h.reader.reads.isEmpty)
        #expect(h.launcher.launches.isEmpty)
        // Второй экземпляр не запускается (FR-008).
        #expect(await h.supervisor.start() == .rejected)
        #expect(h.launcher.launches.isEmpty)
    }

    @Test func crashAfterTheProcessEndedRemovesTheRecord() async {
        // Запись `running`, процесса нет: итог «отсутствует».
        let h = Harness()
        h.store.setContent(.record(Self.running))

        await h.supervisor.recover()

        #expect(h.store.content == .absent)
        #expect(await h.status.process == .stopped)
        #expect(h.exitWatcher.active.isEmpty)
        #expect(await h.supervisor.start() == .accepted)
    }

    @Test func recordOfAnotherBootSessionIsRemoved() async {
        let h = Harness()
        h.store.setContent(.record(Self.running))
        Self.processIsRunning(h)
        h.inspector.setBootSessionUUID("OTHER-BOOT-SESSION")

        await h.supervisor.recover()

        #expect(h.store.content == .absent)
        #expect(await h.status.process == .stopped)
    }

    // MARK: - Процесс под управлением после восстановления

    @Test func adoptedProcessIsStoppedByItsToken() async {
        let h = Harness()
        h.store.setContent(.record(Self.running))
        Self.processIsRunning(h)
        await h.supervisor.recover()
        // Восстановленный процесс не дочерний: о завершении сообщает событие ядра.
        h.sender.onSend { [exitWatcher = h.exitWatcher] sent in
            if sent.signal == .interrupt { exitWatcher.fire(pid: sent.token.pid) }
        }

        #expect(await h.supervisor.stop() == .accepted)

        #expect(h.sender.sent.map(\.token) == [Self.token])
        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
        #expect(h.store.content == .absent)
    }

    @Test func adoptedProcessThatEndsByItselfFailsWithAnUnknownReason() async {
        let h = Harness()
        h.store.setContent(.record(Self.running))
        Self.processIsRunning(h)
        await h.supervisor.recover()

        h.exitWatcher.fire(pid: Self.pid)

        #expect(await h.reaches(.failed(.unknown)))
        #expect(await h.status.process.label == "Failed (unknown reason)")
        #expect(h.store.content == .absent)
        #expect(h.launcher.launches.isEmpty)
    }

    @Test func exitBetweenTheConfirmationAndTheAdoptionIsNotLost() async {
        // Процесс завершается после подтверждения принадлежности, но раньше,
        // чем супервизор привязал экземпляр: событие не должно пропасть.
        let h = Harness()
        h.store.setContent(.record(Self.launching))
        Self.processIsRunning(h)
        // Запись дополняется уже после подтверждения: в этот момент и приходит событие.
        h.store.onSave { [watcher = h.exitWatcher] _ in watcher.fire(pid: Self.pid) }

        await h.supervisor.recover()

        // Восстановленный процесс завершился сам: причина неизвестна, `Running` не остаётся.
        #expect(await h.reaches(.failed(.unknown)))
        #expect(await h.status.managed == nil)
        #expect(h.store.content == .absent)
        #expect(h.exitWatcher.active.isEmpty)
        #expect(h.sender.sent.isEmpty)
        #expect(h.logTexts.contains("Process exited for an unknown reason."))
        // Новый экземпляр запускается обычной командой Start.
        h.store.onSave(nil)
        #expect(await h.supervisor.start() == .accepted)
        #expect(await h.status.process == .running)
        #expect(h.launcher.launches.count == 1)
    }

    @Test func adoptedProcessIsReplacedByARestart() async {
        let h = Harness()
        h.store.setContent(.record(Self.running))
        Self.processIsRunning(h)
        await h.supervisor.recover()
        h.sender.onSend { [exitWatcher = h.exitWatcher] sent in
            if sent.signal == .interrupt { exitWatcher.fire(pid: sent.token.pid) }
        }

        #expect(await h.supervisor.restart() == .accepted)

        // Новый экземпляр запущен приложением: адреса — из текущей конфигурации, вывод доступен.
        let managed = await h.status.managed
        #expect(managed?.origin == .launched)
        #expect(managed?.output == .receiving)
        #expect(managed?.listeners.map(\.port) == [18088, 11080])
        #expect(managed?.token == Harness.token(h.pid(1)))
        #expect(h.launcher.launches.count == 1)
    }

    // MARK: - Прежний процесс не удаётся проверить

    @Test func unavailableDetailsAreRetriedAndThenBlockTheStart() async {
        let h = Harness()
        h.store.setContent(.record(Self.running))
        h.inspector.setTokens([.failure(.unavailable(systemErrorCode: nil))], forPID: Self.pid)

        await h.supervisor.recover()

        // До трёх проверок с паузой между ними; процесс не взят, сигналов нет, запись сохранена.
        #expect(h.inspector.tokenCalls.count == Recovery.attempts)
        #expect(h.recoveryPauses.used == Recovery.attempts - 1)
        var status = await h.status
        #expect(status.process == .stopped)
        #expect(status.managed == nil)
        #expect(status.notice == .previousProcessUnverifiable)
        #expect(h.store.content == .record(Self.running))
        #expect(h.sender.sent.isEmpty)
        #expect(h.exitWatcher.active.isEmpty)

        // Start отклонён сообщением; второй процесс не запущен.
        #expect(await h.supervisor.start() == .rejected)
        status = await h.status
        #expect(status.notice.map { MessageCatalogue.text(for: $0.message) } == "Previous wireproxy process cannot be verified.")
        #expect(h.launcher.launches.isEmpty)
        #expect(h.reader.reads.isEmpty)
        #expect(h.store.content == .record(Self.running))

        // Проверка повторяется перед каждой командой Start: сведения появились — процесс взят под управление.
        Self.processIsRunning(h)
        #expect(await h.supervisor.start() == .accepted)
        status = await h.status
        #expect(status.process == .running)
        #expect(status.managed?.origin == .adopted)
        #expect(status.notice == nil)
        #expect(h.launcher.launches.isEmpty)
    }

    @Test func contradictingTraitsBlockTheStartWithoutRetries() async {
        let h = Harness()
        h.store.setContent(.record(Self.running))
        // Процесс с этим PID и версией PID есть, но маркер другой.
        Self.processIsRunning(h, marker: "6F1B2C3D-0000-4000-8000-0000000000FF")

        await h.supervisor.recover()

        #expect(h.recoveryPauses.used == 0)
        #expect(await h.status.notice == .previousProcessUnverifiable)
        #expect(await h.status.managed == nil)
        #expect(h.store.content == .record(Self.running))
        #expect(h.sender.sent.isEmpty)
        #expect(await h.supervisor.start() == .rejected)
        #expect(h.launcher.launches.isEmpty)
        #expect(h.sender.sent.isEmpty)
    }

    @Test func unreadableRecordBlocksTheStartEvenIfTheAddressesAreFree() async {
        // Прежний процесс работает, запись недоступна, адреса новой конфигурации свободны.
        let h = Harness()
        h.store.setContent(.unavailable)
        Self.processIsRunning(h)

        await h.supervisor.recover()
        #expect(await h.status.notice == .previousProcessUnverifiable)

        #expect(await h.supervisor.start() == .rejected)
        #expect(h.launcher.launches.isEmpty)
        #expect(h.probe.calls.isEmpty)
        #expect(h.preflight.requests.isEmpty)
        #expect(h.store.content == .unavailable)
        #expect(h.store.operations.allSatisfy { $0 == .read })
        #expect(h.sender.sent.isEmpty)
    }

    /// Подтверждающий (003, T003): автоматический запуск при запуске Manager —
    /// это команда Start без предварительного восстановления; при
    /// неподтверждаемом прежнем экземпляре она ничего не запускает (FR-004).
    @Test func startWithoutRecoveryDoesNotLaunchWhenThePreviousInstanceIsUnverifiable() async {
        let h = Harness()
        h.store.setContent(.unavailable)
        Self.processIsRunning(h)

        #expect(await h.supervisor.start() == .rejected)

        #expect(await h.status.notice == .previousProcessUnverifiable)
        #expect(await h.status.process == .stopped)
        #expect(h.launcher.launches.isEmpty)
        #expect(h.preflight.requests.isEmpty)
        #expect(h.store.content == .unavailable)
        #expect(h.sender.sent.isEmpty)
    }

    @Test func recordFoundOnlyAtTheStartCommandIsHandledTheSameWay() async {
        // Восстановление при запуске приложения не вызывалось: проверка идёт перед командой Start.
        let h = Harness()
        h.store.setContent(.record(Self.running))
        Self.processIsRunning(h)

        #expect(await h.supervisor.start() == .accepted)

        #expect(await h.status.managed?.origin == .adopted)
        #expect(h.launcher.launches.isEmpty)
    }
}
