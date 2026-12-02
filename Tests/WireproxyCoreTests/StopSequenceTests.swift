import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Остановка по токену с порогами 5 и 6 секунд (FR-009, FR-057, SC-003, SC-017, SC-018).
@Suite struct StopSequenceTests {
    typealias Harness = SupervisorHarness

    @Test func interruptIsSentByTheTokenOfTheInstance() async {
        let h = Harness()
        h.exitOnInterrupt()
        _ = await h.supervisor.start()

        #expect(await h.supervisor.stop() == .accepted)

        #expect(h.sender.sent.map(\.signal) == [.interrupt])
        #expect(h.sender.sent.map(\.token) == [Harness.token(h.pid(1))])
        #expect(await h.status.process == .stopped)
        #expect(h.store.content == .absent)
        // Таймеры остановки сняты.
        #expect(h.clock.pendingTimerCount == 0)
    }

    @Test func killFollowsAfterFiveSeconds() async {
        let h = Harness()
        h.exitOnKillOnly()
        _ = await h.supervisor.start()
        let stopping = Task { await h.supervisor.stop() }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        #expect(h.sender.sent.map(\.signal) == [.interrupt])

        // До пяти секунд — только корректная остановка.
        h.clock.advance(by: .milliseconds(4999))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
        #expect(await h.status.process == .stopping)

        h.clock.advance(by: .milliseconds(1))
        #expect(await stopping.value == .accepted)
        #expect(h.sender.sent.map(\.signal) == [.interrupt, .kill])
        #expect(h.sender.sent.map(\.token) == [Harness.token(h.pid(1)), Harness.token(h.pid(1))])
        #expect(await h.status.process == .stopped)
        #expect(h.clock.pendingTimerCount == 0)
    }

    @Test func stopFailsAfterSixSecondsAndTheProcessStaysRunning() async {
        let h = Harness()
        _ = await h.supervisor.start()
        let stopping = Task { await h.supervisor.stop() }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })

        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        #expect(await h.status.process == .stopping)
        h.clock.advance(by: .milliseconds(999))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await h.status.process == .stopping)
        h.clock.advance(by: .milliseconds(1))

        #expect(await stopping.value == .accepted)
        // Сообщение показано отдельно от состояния; новых состояний нет (FR-057).
        let status = await h.status
        #expect(status.process == .running)
        #expect(status.notice == .stopFailed)
        #expect(status.notice.map { MessageCatalogue.text(for: $0.message) } == "Stop failed")
        #expect(status.managed?.token == Harness.token(h.pid(1)))
        #expect(h.store.content != .absent)
        #expect(h.clock.pendingTimerCount == 0)

        // Остановку можно повторить.
        h.exitOnInterrupt()
        #expect(await h.supervisor.stop() == .accepted)
        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
    }

    @Test func withoutATokenNoSignalIsSentAndStopFails() async {
        // Принадлежность запущенного процесса не подтверждена: токена нет (FR-015).
        let h = Harness(unverifiableLaunch: true)
        _ = await h.supervisor.start()
        #expect(await h.status.process == .running)
        #expect(await h.status.managed == nil)

        #expect(await h.supervisor.stop() == .accepted)

        #expect(h.sender.sent.isEmpty)
        #expect(await h.status.process == .running)
        #expect(await h.status.notice == .stopFailed)
        #expect(h.clock.pendingTimerCount == 0)
    }

    @Test func noSuchProcessIsASuccessfulStopOnceTheAbsenceIsConfirmed() async {
        let h = Harness()
        _ = await h.supervisor.start()
        h.sender.setOutcome(.noSuchProcess, for: .interrupt)
        // Процесса с этим PID больше нет.
        h.inspector.setTokens([.failure(.noSuchProcess)], forPID: h.pid(1))

        #expect(await h.supervisor.stop() == .accepted)

        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
        #expect(h.store.content == .absent)
        #expect(h.clock.pendingTimerCount == 0)
    }

    @Test func noSuchProcessWithoutConfirmedAbsenceWaitsForTheExit() async {
        let h = Harness()
        _ = await h.supervisor.start()
        h.sender.setOutcome(.noSuchProcess, for: .interrupt)

        // Токен по-прежнему тот же: отсутствие не подтверждено, остановка ждёт события завершения.
        let stopping = Task { await h.supervisor.stop() }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        #expect(await h.status.process == .stopping)
        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 0))
        #expect(await stopping.value == .accepted)
        #expect(await h.status.process == .stopped)
    }

    @Test func refusedSignalIsAStopFailureAtOnce() async {
        let h = Harness()
        _ = await h.supervisor.start()
        h.sender.setOutcome(.failed(systemErrorCode: EPERM), for: .interrupt)

        #expect(await h.supervisor.stop() == .accepted)

        let status = await h.status
        #expect(status.process == .running)
        #expect(status.notice == .stopFailed)
        #expect(h.sender.sent.map(\.signal) == [.interrupt])
        #expect(h.clock.pendingTimerCount == 0)
    }

    @Test func addressesTakenByAnotherProcessDoNotAffectTheStop() async {
        // Прежние адреса заняты другим процессом: остановка успешна, показано `Stopped` (US1-24).
        let h = Harness()
        h.exitOnInterrupt()
        _ = await h.supervisor.start()
        h.probe.setOccupied([
            ListenAddress(host: "127.0.0.1", port: 18088, transport: .tcp), ListenAddress(host: "127.0.0.1", port: 11080, transport: .tcp),
        ])
        let checksBefore = h.probe.calls.count

        _ = await h.supervisor.stop()

        #expect(await h.status == SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil))
        // Остановка адреса не проверяет и посторонним процессам сигналов не отправляет.
        #expect(h.probe.calls.count == checksBefore)
        #expect(h.sender.sent.count == 1)
    }

    // MARK: - Подтверждение завершения на границах остановки (FR-009, FR-053, FR-057)

    static let stopped = SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil)

    @Test func killAnsweredWithNoSuchProcessIsASuccessfulStopOnceTheAbsenceIsConfirmed() async {
        let h = Harness()
        _ = await h.supervisor.start()
        let stopping = Task { await h.supervisor.stop() }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        // К пятой секунде процесса уже нет, а событие завершения ещё не обработано.
        h.sender.setOutcome(.noSuchProcess, for: .kill)
        h.inspector.setTokens([.failure(.noSuchProcess)], forPID: h.pid(1))

        h.clock.advance(by: .seconds(5))

        // Остановка успешна сразу, не дожидаясь шестой секунды.
        #expect(await h.reaches(.stopped))
        #expect(h.clock.pendingTimerCount == 0)
        h.clock.advance(by: .seconds(1))
        #expect(await stopping.value == .accepted)
        #expect(await h.status == Self.stopped)
        #expect(h.sender.sent.map(\.signal) == [.interrupt, .kill])
        #expect(h.store.content == .absent)
    }

    @Test func absenceConfirmedAtTheLimitIsASuccessfulStop() async {
        let h = Harness()
        _ = await h.supervisor.start()
        let stopping = Task { await h.supervisor.stop() }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        h.sender.setOutcome(.noSuchProcess, for: .kill)
        // На пятой секунде система ещё отвечает прежним токеном, на шестой — что процесса нет.
        h.inspector.setTokens([.success(Harness.token(h.pid(1))), .failure(.noSuchProcess)], forPID: h.pid(1))

        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await h.status.process == .stopping)
        h.clock.advance(by: .seconds(1))

        // Перед объявлением тайм-аута отсутствие процесса проверено: это остановка, а не `Stop failed`.
        #expect(await stopping.value == .accepted)
        #expect(await h.status == Self.stopped)
        #expect(h.store.content == .absent)
        #expect(h.clock.pendingTimerCount == 0)
    }

    @Test func deliveredKillWithoutAnEventIsCheckedForAbsenceAtTheLimit() async {
        let h = Harness()
        _ = await h.supervisor.start()
        let stopping = Task { await h.supervisor.stop() }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        // Сигнал доставлен, событие завершения не пришло, но процесса уже нет.
        h.inspector.setTokens([.failure(.noSuchProcess)], forPID: h.pid(1))

        h.clock.advance(by: .seconds(1))

        #expect(await stopping.value == .accepted)
        #expect(await h.status == Self.stopped)
        #expect(h.store.content == .absent)
    }

    @Test func lateTerminationAfterAFailedStopIsStillAStop() async {
        let h = Harness()
        _ = await h.supervisor.start()
        let stopping = Task { await h.supervisor.stop() }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        h.clock.advance(by: .seconds(1))
        // Исход команды: остановка не удалась, процесс работает.
        #expect(await stopping.value == .accepted)
        #expect(await h.status.process == .running)
        #expect(await h.status.notice == .stopFailed)

        // Процесс завершился позже от сигнала приложения: это остановка, а не сбой (FR-053).
        h.launcher.terminate(pid: h.pid(1), with: .signaled(signal: 9))

        #expect(await h.reaches(.stopped))
        #expect(await h.status == Self.stopped)
        #expect(h.store.content == .absent)
        #expect(!h.logTexts.contains { $0.hasPrefix("Process ") })
    }

    /// Доводит остановку до `Stop failed`: оба сигнала отправлены, процесс работает.
    static func failTheStop(_ h: Harness) async {
        _ = await h.supervisor.start()
        let stopping = Task { await h.supervisor.stop() }
        #expect(await h.eventually { h.clock.pendingTimerCount == 2 })
        h.clock.advance(by: .seconds(5))
        #expect(await h.eventually { h.sender.sent.count == 2 })
        h.clock.advance(by: .seconds(1))
        #expect(await stopping.value == .accepted)
        #expect(await h.status.process == .running)
        #expect(await h.status.notice == .stopFailed)
    }

    @Test func lateTerminationByASignalTheApplicationDidNotSendIsAFailure() async {
        // После шестисекундного тайм-аута процесс завершён посторонним `SIGTERM`:
        // приложение такого сигнала не отправляет, это сбой, а не остановка (FR-021).
        let h = Harness()
        await Self.failTheStop(h)

        h.launcher.terminate(pid: h.pid(1), with: .signaled(signal: SIGTERM))

        #expect(await h.reaches(.failed(.signal(SIGTERM))))
        #expect(await h.status.managed == nil)
        #expect(h.store.content == .absent)
        #expect(h.logTexts.contains("Process terminated by signal 15."))
        // После сбоя новый запуск доступен.
        #expect(await h.supervisor.start() == .accepted)
    }

    @Test func lateTerminationByASignalThatWasNotDeliveredIsAFailure() async {
        // `SIGKILL` приложения не доставлен: завершение по `SIGKILL` вызвано не им.
        let h = Harness()
        h.sender.setOutcome(.failed(systemErrorCode: EPERM), for: .kill)
        await Self.failTheStop(h)

        h.launcher.terminate(pid: h.pid(1), with: .signaled(signal: SIGKILL))

        #expect(await h.reaches(.failed(.signal(SIGKILL))))
        #expect(h.store.content == .absent)

        // Доставленный `SIGINT` — причина завершения по `SIGINT`: это остановка.
        let interrupted = Harness()
        interrupted.sender.setOutcome(.failed(systemErrorCode: EPERM), for: .kill)
        await Self.failTheStop(interrupted)
        interrupted.launcher.terminate(pid: interrupted.pid(1), with: .signaled(signal: SIGINT))
        #expect(await interrupted.reaches(.stopped))
        #expect(await interrupted.status == Self.stopped)
    }

    @Test func lateExitWhoseCauseCannotBeEstablishedIsAStop() async {
        // Процесс завершился с кодом уже после тайм-аута. Код не говорит, чем
        // вызвано завершение, а сигнал остановки ему доставлен: это остановка (FR-053).
        let h = Harness()
        await Self.failTheStop(h)

        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 0))

        #expect(await h.reaches(.stopped))
        #expect(await h.status == Self.stopped)
        #expect(!h.logTexts.contains { $0.hasPrefix("Process ") })
    }

    @Test func lateExitWithACodeAfterOnlyTheKillWasDeliveredIsAFailure() async {
        // `SIGINT` экземпляру не доставлен, доставлен только `SIGKILL`. От `SIGKILL`
        // процесс с кодом не выходит: поздний выход с кодом — не результат остановки (FR-021).
        let h = Harness()
        h.sender.setOutcome(.noSuchProcess, for: .interrupt)
        await Self.failTheStop(h)

        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 3))

        #expect(await h.reaches(.failed(.exitCode(3))))
        #expect(await h.status.managed == nil)
        #expect(h.store.content == .absent)
        #expect(h.logTexts.contains("Process exited with code 3."))

        // Тот же `SIGKILL` как причина завершения остаётся остановкой.
        let killed = Harness()
        killed.sender.setOutcome(.noSuchProcess, for: .interrupt)
        await Self.failTheStop(killed)
        killed.launcher.terminate(pid: killed.pid(1), with: .signaled(signal: SIGKILL))
        #expect(await killed.reaches(.stopped))
        #expect(await killed.status == Self.stopped)
    }

    @Test func terminationAfterARefusedSignalIsAFailure() async {
        // Сигнал не доставлен: приложение процесс не останавливало, его завершение — сбой.
        let h = Harness()
        _ = await h.supervisor.start()
        h.sender.setOutcome(.failed(systemErrorCode: EPERM), for: .interrupt)
        _ = await h.supervisor.stop()
        #expect(await h.status.notice == .stopFailed)

        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 3))

        #expect(await h.reaches(.failed(.exitCode(3))))
        #expect(h.logTexts.contains("Process exited with code 3."))
    }
}
