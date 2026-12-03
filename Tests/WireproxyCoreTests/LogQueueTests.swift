import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore

/// Очередь записей приложения (целевое ревью US3 №8; FR-068, SC-002, SC-004,
/// SC-013): запись в лог, задержанная искусственно, не задерживает ни
/// следующую команду супервизора и планировщика, ни доставку события
/// завершения процесса. Очередь ограничена; при переполнении новая запись
/// теряется. Медленный диск подставным хранилищем имитируется, не создаётся.
@Suite(.timeLimit(.minutes(1))) struct LogQueueTests {
    @Test func theNextCommandIsHandledWhileALogWriteIsDelayed() async {
        let h = SupervisorHarness(queuedLog: true)
        h.exitOnInterrupt()
        h.log.holdMessages()
        defer { h.log.releaseMessages() }

        // Start пишет `Configuration validated`: запись задержана, команда — нет.
        // Ожидания ограничены по времени: задержанная запись не должна подвесить и сам тест.
        let started = Task { await h.supervisor.start() }
        #expect(await h.eventually(.seconds(1)) { await h.status.process == .running })
        let stopped = Task { await h.supervisor.stop() }
        #expect(await h.eventually(.seconds(1)) { await h.status.process == .stopped })
        h.log.releaseMessages()
        #expect(await started.value == .accepted)
        _ = await stopped.value
        #expect(await h.eventually { h.logTexts == ["Configuration validated"] })
    }

    @Test func theTerminationIsDeliveredAndTheNextCommandHandledWhileTheCrashRecordIsDelayed() async {
        let h = SupervisorHarness(queuedLog: true)
        _ = await h.supervisor.start()
        #expect(await h.eventually { h.logTexts == ["Configuration validated"] })
        h.log.holdMessages()
        defer { h.log.releaseMessages() }

        h.launcher.terminate(pid: h.pid(1), with: .exited(code: 3))
        #expect(await h.eventually(.seconds(1)) { await h.status.process == .failed(.exitCode(3)) })
        // Следующая команда после сбоя обрабатывается, хотя запись о сбое ещё не сделана.
        let restarted = Task { await h.supervisor.start() }
        #expect(await h.eventually(.seconds(1)) { await h.status.process == .running })
        h.log.releaseMessages()
        _ = await restarted.value
        #expect(await h.eventually { h.logTexts == ["Configuration validated", "Process exited with code 3.", "Configuration validated"] })
    }

    @Test func checkNowIsHandledWhileTheFailureRecordIsDelayed() async {
        let h = SchedulerHarness(queuedLog: true)
        await h.scheduler.processAdopted([SchedulerHarness.http])
        #expect(await h.pending(1))
        h.log.holdMessages()
        defer { h.log.releaseMessages() }
        h.complete(SchedulerHarness.httpPort, SchedulerHarness.refused)
        #expect(await h.eventually(.seconds(1)) { h.publications.all.last?.first.map { if case .unavailable = $0.state { true } else { false } } ?? false })

        // Check Now после неудачной проверки принимается, пока запись о ней задержана.
        let accepted = Task { await h.scheduler.checkNow() }
        #expect(await h.eventually(.seconds(1)) { h.probe.pendingRequests.count == 1 })
        h.log.releaseMessages()
        #expect(await accepted.value == .accepted)
        #expect(await h.eventually { h.logTexts.count == 1 })
    }

    @Test func theQueueIsBoundedAndKeepsTheOrder() async {
        let log = FakeLogStore()
        let queued = QueuedLogStore(log)
        log.holdMessages()
        // Добавление не ждёт записи: все вызовы возвращаются, пока запись задержана.
        let appended = Mutex(false)
        Thread.detachNewThread {
            for code in 0..<Int32(QueuedLogStore.pendingLimit + 20) {
                queued.appendMessage(.processCrashed(.exitCode(code)), createdAt: Date())
            }
            appended.withLock { $0 = true }
        }
        let limit = ContinuousClock.now + .seconds(1)
        while !appended.withLock({ $0 }), ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(appended.withLock { $0 })
        log.releaseMessages()
        let expected = (0..<Int32(QueuedLogStore.pendingLimit)).map { "Process exited with code \($0)." }
        let deadline = ContinuousClock.now + .seconds(3)
        while log.allRecords.count < expected.count, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(log.allRecords.map { String(decoding: $0.text, as: UTF8.self) } == expected)
    }
}
