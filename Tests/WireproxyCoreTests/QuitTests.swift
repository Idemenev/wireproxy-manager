import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Выход из приложения (FR-012, FR-059, FR-066, SC-003, SC-017, SC-018).
@Suite struct QuitTests {
    typealias Harness = SupervisorHarness

    @Test func quitWithoutAProcessIsAllowedAtOnce() async {
        let h = Harness()
        #expect(await h.supervisor.prepareToQuit(.user))
        #expect(await h.supervisor.prepareToQuit(.system))
        #expect(h.sender.sent.isEmpty)
        #expect(h.launcher.launches.isEmpty)
    }

    @Test func quitStopsTheRunningProcess() async {
        let h = Harness()
        h.exitOnInterrupt()
        _ = await h.supervisor.start()

        #expect(await h.supervisor.prepareToQuit(.user))

        // После выхода не остаётся экземпляров, запущенных приложением.
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
        #expect(h.launcher.runningPIDs.isEmpty)
        #expect(h.store.content == .absent)
        #expect(await h.status.process == .stopped)
    }

    @Test func failedStopCancelsTheQuitOfTheUser() async {
        let h = Harness()
        _ = await h.supervisor.start()
        let quitting = Task { await h.supervisor.prepareToQuit(.user) }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        h.clock.advance(by: .seconds(1))

        // Выход отменён: приложение работает, показано `Stop failed` (US1-22).
        #expect(await quitting.value == false)
        let status = await h.status
        #expect(status.process == .running)
        #expect(status.notice == .stopFailed)

        // Выход можно повторить.
        h.exitOnInterrupt()
        #expect(await h.supervisor.prepareToQuit(.user))
        #expect(await h.status.process == .stopped)
    }

    @Test func lateExitAfterACancelledQuitGivesStoppedAndDoesNotQuit() async {
        let h = Harness()
        _ = await h.supervisor.start()
        let quitting = Task { await h.supervisor.prepareToQuit(.user) }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        h.clock.advance(by: .seconds(1))
        #expect(await quitting.value == false)

        // Процесс завершился уже после отменённого выхода.
        h.launcher.terminate(pid: h.pid(1), with: .signaled(signal: 9))

        #expect(await h.reaches(.stopped))
        #expect(await h.status.notice == nil)
        // Выход не возобновлён: приложение работает и принимает команды.
        #expect(await h.supervisor.start() == .accepted)
        #expect(await h.status.process == .running)
    }

    @Test func quitOfTheSystemTriesToStopAndThenAgrees() async {
        // Процесс не завершился: система всё равно получает согласие (FR-059).
        let h = Harness()
        _ = await h.supervisor.start()
        let quitting = Task { await h.supervisor.prepareToQuit(.system) }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        h.clock.advance(by: .seconds(1))
        #expect(await quitting.value)
        #expect(h.sender.sent.map(\.signal) == [.interrupt, .kill])

        // Процесс завершился: согласие после остановки.
        let stopped = Harness()
        stopped.exitOnInterrupt()
        _ = await stopped.supervisor.start()
        #expect(await stopped.supervisor.prepareToQuit(.system))
        #expect(stopped.launcher.runningPIDs.isEmpty)
    }

    @Test func quitDuringTheStartCancelsThePendingLaunchAndEndsTheCheck() async {
        let h = Harness()
        h.preflight.hold()
        let starting = Task { await h.supervisor.start() }
        #expect(await h.eventually { h.preflight.isRunning })

        #expect(await h.supervisor.prepareToQuit(.user))

        // Процесс проверки завершён, запуск отменён: ни записи, ни процесса (FR-066).
        #expect(h.preflight.cancellations == 1)
        _ = await starting.value
        #expect(h.launcher.launches.isEmpty)
        #expect(h.store.content == .absent)
        #expect(await h.status.process == .stopped)
        #expect(h.sender.sent.isEmpty)
    }

    // MARK: - Отмена на границах подготовки и запуска (FR-066)

    /// Подаёт выход, пока операция стоит на паузе, и отпускает её, когда отмена уже выставлена.
    static func quit(_ h: Harness, during pause: Pause) async -> Task<Bool, Never> {
        #expect(await h.eventually { pause.isEntered })
        let quitting = Task { await h.supervisor.prepareToQuit(.user) }
        #expect(await h.eventually { h.journal.all.contains("cancel preflight") })
        pause.release()
        return quitting
    }

    @Test func quitWhileTheConfigurationIsBeingReadStartsNoCheck() async {
        // Выход приходит во время чтения конфигурации: процесса проверки ещё нет,
        // и разовая отмена идущей проверки ничего не завершает.
        let h = Harness()
        let reading = Pause()
        h.reader.onRead { _ in reading.hit() }
        reading.arm()
        let starting = Task { await h.supervisor.start() }

        let quitting = await Self.quit(h, during: reading)

        #expect(await quitting.value)
        _ = await starting.value
        // Предварительная проверка не запускалась: ни процесса проверки, ни записи, ни процесса.
        #expect(h.preflight.requests.isEmpty)
        #expect(h.launcher.launches.isEmpty)
        #expect(h.store.content == .absent)
        #expect(h.sender.sent.isEmpty)
        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
    }

    @Test func quitWhileTheRestartIsReadingTheConfigurationStartsNoCheck() async {
        let h = Harness()
        h.exitOnInterrupt()
        _ = await h.supervisor.start()
        let reading = Pause()
        h.reader.onRead { _ in reading.hit() }
        reading.arm()
        let restarting = Task { await h.supervisor.restart() }

        let quitting = await Self.quit(h, during: reading)

        #expect(await quitting.value)
        _ = await restarting.value
        // Проверка нового снимка не запускалась; прежний экземпляр остановлен, нового нет.
        #expect(h.preflight.requests.count == 1)
        #expect(h.launcher.launches.count == 1)
        #expect(h.launcher.runningPIDs.isEmpty)
        #expect(h.store.content == .absent)
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
    }

    @Test func quitAcceptedBeforeTheLaunchBoundaryCreatesNoProcess() async {
        // Последний шаг перед границей запуска — сохранение записи намерения.
        // Отмена, принятая до границы, процесса не создаёт (FR-066, US1-36).
        let h = Harness()
        // Если процесс всё же будет запущен, выход остановит его, и тест не зависнет.
        h.exitOnInterrupt()
        let saving = Pause()
        h.store.onSave { record in if record.state == .launching { saving.hit() } }
        saving.arm()
        let starting = Task { await h.supervisor.start() }

        let quitting = await Self.quit(h, during: saving)

        #expect(await quitting.value)
        _ = await starting.value
        // Процесс не создавался, запись этого запуска убрана.
        #expect(!h.journal.all.contains("launch"))
        #expect(h.launcher.launches.isEmpty)
        #expect(h.store.content == .absent)
        #expect(h.sender.sent.isEmpty)
        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
    }

    @Test func quitWhileTheRestartSavesTheLaunchingRecordStartsNoNewInstance() async {
        let h = Harness()
        h.exitOnInterrupt()
        _ = await h.supervisor.start()
        let saving = Pause()
        h.store.onSave { record in if record.state == .launching { saving.hit() } }
        saving.arm()
        let restarting = Task { await h.supervisor.restart() }

        let quitting = await Self.quit(h, during: saving)

        #expect(await quitting.value)
        _ = await restarting.value
        // Прежний экземпляр остановлен перезапуском, новый не запущен.
        #expect(h.launcher.launches.count == 1)
        #expect(h.launcher.runningPIDs.isEmpty)
        #expect(h.store.content == .absent)
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
        #expect(await h.status.process == .stopped)
    }

    @Test func quitDuringTheCreationOfTheProcessIsAcceptedAfterItAndStopsTheInstance() async {
        // Граница запуска пройдена, процесс создаётся. Отмена принимается только
        // после его создания: экземпляр уже есть и останавливается по правилам
        // выхода (FR-066, FR-012).
        let h = Harness()
        h.exitOnInterrupt()
        h.launchPause.arm()
        let starting = Task { await h.supervisor.start() }
        #expect(await h.eventually { h.launchPause.isEntered })
        let quitting = Task { await h.supervisor.prepareToQuit(.user) }

        // Пока процесс создаётся, отмена не принята.
        let acceptedDuringTheCreation = await h.eventually(.milliseconds(300)) { h.journal.all.contains("cancel preflight") }
        #expect(!acceptedDuringTheCreation)
        #expect(h.launcher.launches.isEmpty)
        h.launchPause.release()

        #expect(await quitting.value)
        _ = await starting.value
        #expect(h.launcher.launches.count == 1)
        #expect(h.launcher.runningPIDs.isEmpty)
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
        #expect(h.store.content == .absent)
        #expect(await h.status.process == .stopped)
    }

    @Test func quitDuringTheRestartCancelsTheNewInstanceAndStopsThePreviousOne() async {
        // Перезапуск идёт, новый экземпляр ещё не запущен (US1-36).
        let h = Harness()
        h.exitOnInterrupt()
        _ = await h.supervisor.start()
        h.preflight.hold()
        let restarting = Task { await h.supervisor.restart() }
        #expect(await h.eventually { h.preflight.isRunning })

        #expect(await h.supervisor.prepareToQuit(.user))

        _ = await restarting.value
        #expect(h.preflight.cancellations == 1)
        #expect(h.launcher.launches.count == 1)
        #expect(h.launcher.runningPIDs.isEmpty)
        #expect(h.store.content == .absent)
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
    }

    @Test func quitAfterTheNewInstanceWasLaunchedStopsIt() async {
        // Перезапуск завершён, новый экземпляр работает: он останавливается по правилам выхода (US1-37).
        let h = Harness()
        h.exitOnInterrupt()
        _ = await h.supervisor.start()
        _ = await h.supervisor.restart()
        #expect(h.launcher.runningPIDs == [h.pid(2)])

        #expect(await h.supervisor.prepareToQuit(.user))

        #expect(h.launcher.runningPIDs.isEmpty)
        #expect(h.sender.sent.map(\.token) == [Harness.token(h.pid(1)), Harness.token(h.pid(2))])
    }

    @Test func addressesTakenAfterTheStopDoNotPreventTheQuit() async {
        // Прежние адреса заняты другим процессом: выход выполняется (US1-23).
        let h = Harness()
        h.exitOnInterrupt()
        _ = await h.supervisor.start()
        h.probe.setOccupied([ListenAddress(host: "127.0.0.1", port: 18088, transport: .tcp)])
        let checksBefore = h.probe.calls.count

        #expect(await h.supervisor.prepareToQuit(.user))

        #expect(h.probe.calls.count == checksBefore)
        #expect(h.sender.sent.count == 1)
    }

    @Test func quitWhileAStopIsInProgressWaitsForIt() async {
        let h = Harness()
        _ = await h.supervisor.start()
        let stopping = Task { await h.supervisor.stop() }
        #expect(await h.reaches(.stopping))
        let quitting = Task { await h.supervisor.prepareToQuit(.user) }
        try? await Task.sleep(for: .milliseconds(20))
        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 0))

        #expect(await stopping.value == .accepted)
        #expect(await quitting.value)
        // Второго сигнала нет: остановка уже шла.
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
    }

    // MARK: - Несколько запросов выхода

    /// Запрос выхода в отдельной задаче: признак выставляется, когда ответ получен.
    static func request(_ h: Harness, _ initiator: QuitInitiator) -> (answer: Task<Bool, Never>, answered: Flag) {
        let answered = Flag()
        let answer = Task {
            let allowed = await h.supervisor.prepareToQuit(initiator)
            answered.set()
            return allowed
        }
        return (answer, answered)
    }

    @Test(arguments: [[QuitInitiator.user, .system], [.system, .user]])
    func twoQuitRequestsThatWaitedForACommandShareOneStopResult(order: [QuitInitiator]) async {
        // Запрос пользователя и запрос системы ждут конца одной команды — в обоих
        // порядках прихода. Остановка одна, и ни один запрос не получает ответа
        // раньше её результата.
        let h = Harness()
        _ = await h.supervisor.start()
        h.preflight.hold()
        let restarting = Task { await h.supervisor.restart() }
        #expect(await h.eventually { h.preflight.isRunning })

        let first = Self.request(h, order[0])
        // Первый запрос принят: он отменил ожидающий запуск.
        #expect(await h.eventually { h.journal.all.contains("cancel preflight") })
        let second = Self.request(h, order[1])
        _ = await restarting.value
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        #expect(await h.status.process == .stopping)

        // Остановка идёт: ответа нет ни у одного запроса.
        let answeredEarly = await h.eventually(.milliseconds(100)) { first.answered.isSet || second.answered.isSet }
        #expect(!answeredEarly)
        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        h.clock.advance(by: .seconds(1))

        // Остановка не удалась: выход пользователя отменён, системе дано согласие (FR-012, FR-059).
        let user = order[0] == .user ? first : second
        let system = order[0] == .system ? first : second
        #expect(await user.answer.value == false)
        #expect(await system.answer.value)
        #expect(h.sender.sent.map(\.signal) == [.interrupt, .kill])
        #expect(await h.status.notice == .stopFailed)

        // Системе согласие дано: приложение завершается, и команды не принимаются,
        // хотя выход пользователя отменён. Будь команда принята, она прошла бы сразу.
        h.exitOnInterrupt()
        h.preflight.resume()
        #expect(await h.supervisor.restart() == .rejected)
        #expect(await h.supervisor.stop() == .rejected)
        #expect(h.sender.sent.count == 2)
        #expect(h.launcher.launches.count == 1)
        #expect(await h.status.process == .running)
    }

    @Test func quitRequestedDuringTheStopOfAnotherQuitSharesItsResult() async {
        // Второй запрос приходит, когда остановка по первому уже идёт: второй
        // остановки нет, оба получают её результат.
        let h = Harness()
        _ = await h.supervisor.start()
        let first = Self.request(h, .user)
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        let second = Self.request(h, .user)
        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        h.clock.advance(by: .seconds(1))

        #expect(await first.answer.value == false)
        #expect(await h.eventually { second.answered.isSet })
        // Если бы второй запрос начал свою остановку, она закончилась бы здесь, и тест не завис бы.
        h.clock.advance(by: .seconds(6))
        #expect(await second.answer.value == false)
        #expect(h.sender.sent.map(\.signal) == [.interrupt, .kill])
        #expect(h.clock.pendingTimerCount == 0)
        #expect(await h.status.process == .running)

        // Процесс завершается: оба запроса получают согласие после остановки.
        let stopped = Harness()
        _ = await stopped.supervisor.start()
        let earlier = Self.request(stopped, .user)
        #expect(await stopped.eventually { stopped.clock.pendingTimerCount == 2 })
        let later = Self.request(stopped, .user)
        let answeredEarly = await stopped.eventually(.milliseconds(100)) { earlier.answered.isSet || later.answered.isSet }
        #expect(!answeredEarly)
        stopped.launcher.terminate(pid: stopped.pid(1), with: .exited(code: 0))
        #expect(await earlier.answer.value)
        #expect(await later.answer.value)
        #expect(stopped.sender.sent.map(\.signal) == [.interrupt])
    }

    @Test func commandsAreRejectedOnceTheQuitWasAllowed() async {
        let h = Harness()
        #expect(await h.supervisor.prepareToQuit(.user))
        #expect(await h.supervisor.start() == .rejected)
        #expect(h.launcher.launches.isEmpty)
    }
}
