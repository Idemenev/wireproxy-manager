import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore

/// Повторный вход в связь супервизора с планировщиком (R-12): обработчик
/// публикации и обработчик отмены запроса сами сообщают состояние супервизора.
/// Связь не вызывает внешний код под своей блокировкой, и такой вызов безопасен.
@Suite struct CheckReentrancyTests {
    typealias Harness = SchedulerHarness

    /// Планировщик, заданный после создания: на него ссылается его же обработчик.
    final class Box: Sendable {
        let scheduler = Mutex<CheckScheduler?>(nil)
    }

    @Test func statusPublishedFromInsideAPublicationIsRecorded() async {
        let box = Box()
        let probe = FakeConnectivityProbe()
        let published = Mutex(0)
        let scheduler = CheckScheduler(probe: probe, clock: FakeClock(), logStore: FakeLogStore(), checkURL: Harness.checkURL) { _ in
            published.withLock { $0 += 1 }
            // Обработчик публикации сообщает состояние супервизора — тем же входом, что и приложение.
            box.scheduler.withLock { $0 }?.supervisorStatusPublished(Harness.status(.running, endpoints: [Harness.http], notice: .stopFailed))
        }
        box.scheduler.withLock { $0 = scheduler }
        await scheduler.supervisorChanged(Harness.status(.running, endpoints: [Harness.http]))
        await probe.waitForPending(count: 1)

        // Результат проверки публикуется; вызов из обработчика публикации не зависает.
        probe.complete(proxyPort: Harness.httpPort, with: .success)
        while published.withLock({ $0 }) < 2 { await Task.yield() }

        #expect(await scheduler.proxies.map(\.state.isCheckable) == [true])
        box.scheduler.withLock { $0 = nil }
    }

    @Test func statusPublishedFromInsideACancelHandlerIsRecorded() async {
        let h = Harness()
        await h.scheduler.supervisorChanged(Harness.status(.running))
        #expect(await h.pending(2))
        // Обработчик отмены запроса сам сообщает состояние супервизора: процесс остановлен.
        h.probe.onCancel { _ in h.scheduler.supervisorStatusPublished(Harness.status(.stopped)) }

        h.scheduler.supervisorStatusPublished(Harness.status(.stopping))

        // Оба запроса отменены; вызов из обработчика отмены не зависает, состояние применено.
        #expect(await h.eventually { h.probe.cancelledRequests.count == 2 })
        #expect(await h.settles(pending: 0))
        #expect(await h.states.isEmpty)
        h.probe.onCancel(nil)
    }
}
