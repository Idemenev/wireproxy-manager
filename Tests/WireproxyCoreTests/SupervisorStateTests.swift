import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Состояния супервизора (data-model.md `ProcessState`, `OperationNotice`;
/// FR-011, FR-014, FR-021, FR-047, FR-053, FR-055).
@Suite struct SupervisorStateTests {
    typealias Harness = SupervisorHarness

    @Test func startGoesThroughStartingToRunning() async {
        let h = Harness()
        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))

        #expect(await h.supervisor.start() == .accepted)

        let status = await h.status
        #expect(status.process == .running)
        #expect(status.notice == nil)
        #expect(status.managed?.token == Harness.token(h.pid(1)))
        #expect(status.managed?.origin == .launched)
        #expect(status.managed?.listeners.map(\.port) == [18088, 11080])
        #expect(h.publishedLabels == ["Starting", "Running"])
        #expect(h.launcher.launches.count == 1)
        #expect(h.sender.sent.isEmpty)
    }

    @Test func stopGoesThroughStoppingToStopped() async {
        let h = Harness()
        h.exitOnInterrupt()
        _ = await h.supervisor.start()

        #expect(await h.supervisor.stop() == .accepted)

        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
        #expect(h.publishedLabels == ["Starting", "Running", "Stopping", "Stopped"])
        #expect(h.store.content == .absent)
    }

    @Test func commandInATransitionalStateIsRejectedAndNotQueued() async {
        let h = Harness()
        // Запуск идёт: предварительная проверка ещё не завершилась.
        h.preflight.hold()
        let starting = Task { await h.supervisor.start() }
        #expect(await h.reaches(.starting))
        #expect(await h.supervisor.start() == .rejected)
        #expect(await h.supervisor.stop() == .rejected)
        #expect(await h.supervisor.restart() == .rejected)
        h.preflight.resume()
        #expect(await starting.value == .accepted)
        #expect(await h.status.process == .running)

        // Остановка идёт: процесс ещё не завершился.
        let stopping = Task { await h.supervisor.stop() }
        #expect(await h.reaches(.stopping))
        #expect(await h.supervisor.start() == .rejected)
        #expect(await h.supervisor.stop() == .rejected)
        #expect(await h.supervisor.restart() == .rejected)
        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 0))
        #expect(await stopping.value == .accepted)
        #expect(await h.status.process == .stopped)

        // Отклонённые команды не выполнились позже: один запуск, один сигнал.
        try? await Task.sleep(for: .milliseconds(20))
        #expect(h.launcher.launches.count == 1)
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
        #expect(await h.status.process == .stopped)
    }

    @Test func commandThatDoesNotApplyToTheStateIsRejected() async {
        let h = Harness()
        h.exitOnInterrupt()
        // Остановлен: Stop и Restart неприменимы.
        #expect(await h.supervisor.stop() == .rejected)
        #expect(await h.supervisor.restart() == .rejected)
        _ = await h.supervisor.start()
        // Запущен: Start неприменима; второй экземпляр не появляется (FR-008).
        #expect(await h.supervisor.start() == .rejected)
        #expect(h.launcher.launches.count == 1)
        #expect(await h.status.process == .running)
    }

    /// Регрессия ревью US3 (замечание 8): запись о сбое шла до публикации
    /// состояния, и медленный диск задерживал показ `Failed`.
    @Test func theFailureIsPublishedBeforeItsRecordIsWritten() async {
        let h = Harness()
        _ = await h.supervisor.start()
        h.log.holdMessages()
        defer { h.log.releaseMessages() }

        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 3))

        #expect(await h.eventually(.seconds(1)) { h.statuses.all.last?.process == .failed(.exitCode(3)) })
        h.log.releaseMessages()
        #expect(await h.eventually { h.logTexts.last == "Process exited with code 3." })
    }

    @Test(arguments: [
        (ProcessTermination.exited(code: 3), ProcessState.failed(.exitCode(3)), "Failed (exit code: 3)", "Process exited with code 3."),
        (.exited(code: 0), .failed(.exitCode(0)), "Failed (exit code: 0)", "Process exited with code 0."),
        (.signaled(signal: 9), .failed(.signal(9)), "Failed (signal: 9)", "Process terminated by signal 9."),
        (.unknown, .failed(.unknown), "Failed (unknown reason)", "Process exited for an unknown reason."),
    ])
    func terminationWithoutACommandIsAFailureWithItsReason(
        termination: ProcessTermination, state: ProcessState, label: String, message: String
    ) async {
        let h = Harness()
        _ = await h.supervisor.start()

        h.launcher.terminate(pid: h.pid(1), with: termination)

        #expect(await h.reaches(state))
        let status = await h.status
        #expect(status.process.label == label)
        #expect(status.managed == nil)
        #expect(h.store.content == .absent)
        #expect(h.logTexts.last == message)
        // После сбоя новый процесс сам не запускается (FR-014).
        try? await Task.sleep(for: .milliseconds(20))
        h.clock.advance(by: .seconds(120))
        #expect(h.launcher.launches.count == 1)
        #expect(h.clock.pendingTimerCount == 0)
        #expect(await h.status.process == state)
    }

    @Test func launchErrorIsAFailureAndNothingRestartsByItself() async {
        let h = Harness()
        h.launcher.failNextLaunch(with: ProcessLaunchFailure(error: SystemErrorInfo(category: .posix, code: 13)))

        #expect(await h.supervisor.start() == .accepted)

        let status = await h.status
        #expect(status.process == .failed(.launchError))
        #expect(status.process.label == "Failed (launch error)")
        #expect(h.store.content == .absent)
        // Ошибка запуска записана собственным сообщением приложения (FR-055).
        #expect(h.logTexts.last == "Launch failed. File: /Users/tester/awg-wireproxy/build/wireproxy. Error: POSIX 13.")
        try? await Task.sleep(for: .milliseconds(20))
        #expect(h.launcher.launches.isEmpty)
        #expect(h.clock.pendingTimerCount == 0)

        // Запись намерения не сохранена — тоже ошибка запуска.
        let unsaved = Harness()
        unsaved.store.failSaves(with: InstanceRecordStoreFailure(systemErrorCode: EIO))
        _ = await unsaved.supervisor.start()
        #expect(await unsaved.status.process == .failed(.launchError))
        #expect(unsaved.launcher.launches.isEmpty)
    }

    @Test func stopByCommandIsStoppedWhateverTheExitWas() async {
        // Код завершения, отличный от нуля, после команды Stop — штатная остановка (FR-053).
        let h = Harness()
        h.exitOnInterrupt(code: 130)
        _ = await h.supervisor.start()
        _ = await h.supervisor.stop()
        #expect(await h.status.process == .stopped)
        #expect(await h.status.notice == nil)

        // Принудительное завершение через 5 секунд — тоже `Stopped`, без причины.
        let forced = Harness()
        forced.exitOnKillOnly()
        _ = await forced.supervisor.start()
        let stopping = Task { await forced.supervisor.stop() }
        #expect(await forced.eventually { forced.clock.pendingTimerCount == 2 })
        forced.clock.advance(by: .seconds(5))
        #expect(await stopping.value == .accepted)
        #expect(await forced.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
        #expect(forced.logTexts.filter { $0.hasPrefix("Process") }.isEmpty)
    }

    @Test func startFromFailedRunsTheChecksAgain() async {
        let h = Harness()
        _ = await h.supervisor.start()
        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 2))
        #expect(await h.reaches(.failed(.exitCode(2))))

        // Причина устранена: проверки пройдены заново, процесс запущен (US1-11).
        #expect(await h.supervisor.start() == .accepted)
        #expect(await h.status.process == .running)
        #expect(h.preflight.requests.count == 2)
        #expect(h.launcher.launches.count == 2)
    }

    @Test func startFromFailedWithTheCauseStillThereShowsTheCurrentError() async {
        // Отказ проверки перед запуском: показана актуальная ошибка, Start остаётся доступной (US1-44).
        let h = Harness()
        _ = await h.supervisor.start()
        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 2))
        #expect(await h.reaches(.failed(.exitCode(2))))
        h.reader.setFile(Harness.wireguard + "[http]\nBindAddress = 0.0.0.0:18088\n", at: Harness.configPath)

        #expect(await h.supervisor.start() == .accepted)
        var status = await h.status
        #expect(status.process == .stopped)
        guard case .configurationRefused(let message) = status.notice else {
            Issue.record("no refusal notice: \(String(describing: status.notice))")
            return
        }
        #expect(MessageCatalogue.text(for: message).hasPrefix("Configuration refused: BindAddress is not a loopback address."))
        #expect(h.launcher.launches.count == 1)

        // Новая ошибка запуска — новый вариант состояния «Сбой»; Start по-прежнему принимается.
        h.reader.setFile(Harness.config, at: Harness.configPath)
        h.launcher.failNextLaunch(with: ProcessLaunchFailure(error: nil))
        #expect(await h.supervisor.start() == .accepted)
        status = await h.status
        #expect(status.process == .failed(.launchError))
        #expect(status.notice == nil)
        #expect(await h.supervisor.start() == .accepted)
        #expect(await h.status.process == .running)
    }

    @Test func noticeOfAnOperationIsShownApartFromTheStateAndClearedByTheNextCommand() async {
        let h = Harness()
        h.probe.setOccupied([ListenAddress(host: "127.0.0.1", port: 11080, transport: .tcp)])

        _ = await h.supervisor.start()
        var status = await h.status
        #expect(status.process == .stopped)
        #expect(status.notice.map { MessageCatalogue.text(for: $0.message) } == "Proxy address unavailable: 127.0.0.1:11080")
        #expect(h.launcher.launches.isEmpty)

        h.probe.setOccupied([])
        _ = await h.supervisor.start()
        status = await h.status
        #expect(status.process == .running && status.notice == nil)
    }

    @Test func startWithoutPathsInTheSettingsIsRejected() async {
        let h = Harness()
        h.settings.set(nil, for: .configPath)
        #expect(await h.supervisor.start() == .rejected)
        #expect(await h.status.process == .stopped)
        #expect(h.reader.reads.isEmpty)
    }

    @Test func processThatEndsWhileItIsBeingStartedIsAFailure() async {
        // Процесс завершился до подтверждения принадлежности: событие завершения не теряется.
        let h = Harness(unverifiableLaunch: true)
        h.inspector.setDefaultToken(.failure(.noSuchProcess))
        let starting = Task { await h.supervisor.start() }
        #expect(await h.eventually { h.launcher.launches.count == 1 })
        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 1))

        _ = await starting.value
        #expect(await h.reaches(.failed(.exitCode(1))))
        #expect(h.store.content == .absent)
    }
}
