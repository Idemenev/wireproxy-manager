import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore

/// Гонки планировщика проверок (R-12; FR-026 — FR-028, FR-068, FR-069):
/// ответ и срок проверки, стартовый повтор и конец окна, состояние
/// супервизора и запуск либо публикация. Порядок, в котором обработчики
/// получают исполнение, задаётся тестом: время сдвигается без срабатывания
/// таймеров, затем таймеры вызываются по одному.
@Suite struct CheckRaceTests {
    typealias Harness = SchedulerHarness

    static func unavailable(_ reason: CheckFailureReason, _ at: Date) -> ConnectivityState {
        .unavailable(reason: reason, at: at)
    }

    // MARK: - Ответ и срок проверки (FR-026)

    @Test(arguments: [Duration.seconds(5), .milliseconds(5001)])
    func successThatArrivesAtTheDeadlineBeforeTheTimerIsATimeout(elapsed: Duration) async {
        // Взятый под управление процесс: стартового окна нет, результат публикуется сразу.
        let h = Harness()
        await h.scheduler.processAdopted([Harness.http, Harness.socks])
        #expect(await h.pending(2))

        // Срок наступил, но обработчик таймера ещё не получил исполнения; ответы приходят раньше него.
        h.clock.move(by: elapsed)
        h.completeBoth(.success)

        let at = h.wall(Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        #expect(await h.reaches([Self.unavailable(.timedOut, at), Self.unavailable(.timedOut, at)]))
        // Опоздавший обработчик таймера ничего не меняет.
        h.advance(.zero)
        #expect(await h.settles(pending: 0))
        #expect(await h.states == [Self.unavailable(.timedOut, at), Self.unavailable(.timedOut, at)])
    }

    @Test func answerBeforeTheDeadlineIsKeptWhenTheOtherProxyIsLate() async {
        let h = Harness()
        await h.scheduler.processAdopted([Harness.http, Harness.socks])
        #expect(await h.pending(2))
        h.advance(.seconds(4))
        h.complete(Harness.httpPort, .success)
        // Планировщик принял первый ответ до срока.
        #expect(await h.pending(1))
        #expect(await h.settles(pending: 1))

        h.clock.move(by: .seconds(1))
        h.complete(Harness.socksPort, .success)

        #expect(await h.reaches([.available(at: h.wall(5)), Self.unavailable(.timedOut, h.wall(5))]))
    }

    // MARK: - Стартовый повтор и конец окна (FR-027)

    /// Следующая проверка назначена на эту отметку от начала теста.
    static func next(_ h: Harness, at milliseconds: Int64) async -> Bool {
        let moment = h.start.advanced(by: .milliseconds(milliseconds))
        return await h.eventually(.seconds(3)) { await h.scheduler.schedule.nextStart == moment }
    }

    /// Процесс с одним прокси в стартовом окне: первая проверка отклонена
    /// сразу, вторая (с 0,5 с) кончилась по сроку на 5,5 с, третья идёт с 6,5 с.
    static func thirdStartupCheckRunning() async -> Harness? {
        let h = Harness()
        guard await h.startProcess([Harness.http]) else { return nil }
        h.complete(Harness.httpPort, Harness.refused)
        guard await h.pending(0), await next(h, at: 500) else { return nil }
        h.advance(.milliseconds(500))
        guard await h.pending(1) else { return nil }
        h.advance(.seconds(5))
        guard await h.pending(0), await next(h, at: 6500) else { return nil }
        h.advance(.seconds(1))
        guard await h.pending(1) else { return nil }
        return h
    }

    /// Третья стартовая проверка отклонена на отметке 7,9 с: повтор назначен
    /// на 9,9 с, окно кончается на 10-й.
    static func retryPendingJustBeforeTheEndOfTheWindow() async -> Harness? {
        guard let h = await thirdStartupCheckRunning() else { return nil }
        h.advance(.milliseconds(1400))
        h.complete(Harness.httpPort, Harness.refused)
        guard await h.pending(0), await next(h, at: 9900) else { return nil }
        return h
    }

    @Test(arguments: [true, false])
    func startupRetryWhoseHandlerRunsAfterTheWindowDoesNotStart(retryFirst: Bool) async throws {
        let h = try #require(await Self.retryPendingJustBeforeTheEndOfTheWindow())
        let retry = h.start.advanced(by: .milliseconds(9900))
        let windowEnd = h.start.advanced(by: .seconds(10))
        #expect(h.probe.requests.count == 3)
        #expect(await h.states == [.checking])

        // Оба срока прошли, обработчики получают исполнение позже и в заданном порядке.
        h.clock.move(by: .milliseconds(2300))
        for deadline in retryFirst ? [retry, windowEnd] : [windowEnd, retry] {
            h.clock.fire(at: deadline)
            #expect(await h.settles(pending: 0))
        }

        // Нового стартового запроса нет; показан последний результат окна.
        #expect(h.probe.requests.count == 3)
        #expect(await h.reaches([Self.unavailable(.connectionFailed, h.wall(7.9))]))
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        // Следующая проверка — через период от начала последней начатой: 6,5 с + 60 с.
        let periodic = h.start.advanced(by: .milliseconds(66_500))
        #expect(await h.scheduler.schedule.nextStart == periodic)
        #expect(h.clock.pendingDeadlines == [periodic])
        h.advance(.milliseconds(56_299))
        #expect(await h.settles(pending: 0))
        h.advance(.milliseconds(1))
        #expect(await h.pending(1))
        #expect(h.probe.requests.count == 4)
    }

    @Test(arguments: [true, false])
    func checkJoinedByCheckNowEndsAtItsOwnDeadlineWhenTheHandlersAreLate(windowFirst: Bool) async throws {
        // К третьей стартовой проверке, начатой на отметке 6,5 с, присоединяется Check Now.
        let h = try #require(await Self.thirdStartupCheckRunning())
        #expect(await h.scheduler.checkNow() == .accepted)
        let deadline = h.start.advanced(by: .milliseconds(11_500))
        let windowEnd = h.start.advanced(by: .seconds(10))
        #expect(await h.scheduler.run?.deadline == deadline)

        // Конец окна и срок проверки прошли; обработчики опоздали.
        h.clock.move(by: .seconds(6))
        for moment in windowFirst ? [windowEnd, deadline] : [deadline, windowEnd] {
            h.clock.fire(at: moment)
            #expect(await h.settles(pending: windowFirst && moment == windowEnd ? 1 : 0))
        }

        // Присоединённая проверка не отменена концом окна и кончилась по своему сроку; нового запроса нет.
        #expect(await h.reaches([Self.unavailable(.timedOut, h.wall(12.5))]))
        #expect(h.probe.requests.count == 3)
        // Отменены запросы двух проверок, кончившихся по сроку; концом окна — ни один.
        #expect(h.probe.cancelledRequests.count == 2)
    }

    // MARK: - Граница стартового окна (FR-027, FR-068)

    @Test(arguments: [true, false])
    func answerOfAStartupCheckThatArrivesAfterTheWindowChangesNothing(answerFirst: Bool) async throws {
        // Третья стартовая проверка идёт с отметки 6,5 с; окно кончается на 10-й.
        let h = try #require(await Self.thirdStartupCheckRunning())
        let windowEnd = h.start.advanced(by: .seconds(10))

        // Отметка 10,001 с: окно кончилось, обработчик его таймера ещё не получил
        // исполнения. Успешный ответ приходит до него либо после.
        h.clock.move(by: .milliseconds(3501))
        if answerFirst {
            h.complete(Harness.httpPort, .success)
            #expect(await h.settles(pending: 0))
            h.clock.fire(at: windowEnd)
        } else {
            h.clock.fire(at: windowEnd)
            #expect(await h.settles(pending: 0))
            h.complete(Harness.httpPort, .success)
        }
        #expect(await h.settles(pending: 0))

        // Проверку отменил конец окна: показан последний результат окна — тайм-аут
        // второй проверки, — в каком бы порядке ни пришли ответ и обработчик.
        #expect(await h.states == [Self.unavailable(.timedOut, h.wall(5.5))])
        #expect(h.probe.requests.count == 3)
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        #expect(await h.scheduler.schedule.nextStart == h.start.advanced(by: .milliseconds(66_500)))
    }

    @Test func resultOfAStartupCheckIsNotCommittedWhenTheWindowEndsWhileItsLastAnswerIsBeingHandled() async throws {
        // Третья стартовая проверка идёт с отметки 6,5 с. Её успешный ответ пришёл
        // на отметке 9,999 с, а к моменту фиксации результата окно уже кончилось.
        let h = try #require(await Self.thirdStartupCheckRunning())
        let windowEnd = h.start.advanced(by: .seconds(10))
        h.advance(.milliseconds(3499))
        h.points.onPoint { point in
            if point == .committing { h.clock.move(by: .milliseconds(2)) }
        }

        h.complete(Harness.httpPort, .success)
        #expect(await h.settles(pending: 0))

        // Результата у проверки нет: её отменил конец окна; показан последний результат окна.
        #expect(await h.states == [Self.unavailable(.timedOut, h.wall(5.5))])
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        #expect(await h.scheduler.run == nil)
        #expect(await h.scheduler.schedule.nextStart == h.start.advanced(by: .milliseconds(66_500)))
        // Опоздавший обработчик конца окна ничего не меняет.
        h.points.onPoint(nil)
        h.clock.fire(at: windowEnd)
        #expect(await h.settles(pending: 0))
        #expect(await h.states == [Self.unavailable(.timedOut, h.wall(5.5))])
        #expect(h.probe.requests.count == 3)
    }

    @Test func startupRetryThatCrossesTheEndOfTheWindowInsideItsHandlerLeavesTheScheduleUnchanged() async throws {
        // Сценарий повторного ревью: стартовая проверка начата на отметке 0 с, её
        // срок обработан с опозданием на 9,499 с, повтор назначен на 9,999 с.
        let h = Harness()
        #expect(await h.startProcess([Harness.http]))
        h.clock.move(by: .milliseconds(9499))
        h.clock.fire(at: h.start.advanced(by: .seconds(5)))
        #expect(await Self.next(h, at: 9999))
        #expect(await h.settles(pending: 0))

        // Обработчик повтора видит в начале входа 9,999 с, а при запуске — уже 10,001 с.
        h.clock.move(by: .milliseconds(500))
        h.clock.afterNextRead { h.clock.move(by: .milliseconds(2)) }
        h.clock.fire(at: h.start.advanced(by: .milliseconds(9999)))
        #expect(await h.settles(pending: 0))

        // Повтор за границей окна не начат и расписание не изменил: следующая
        // проверка — через период от начала последней начатой, на 60,000 с.
        #expect(await h.scheduler.schedule.nextStart == h.start.advanced(by: .seconds(60)))
        #expect(h.clock.pendingDeadlines.contains(h.start.advanced(by: .seconds(60))))
        #expect(!h.clock.pendingDeadlines.contains(h.start.advanced(by: .milliseconds(70_001))))
        #expect(await h.scheduler.run == nil)
        #expect(h.probe.requests.count == 1 && h.probe.refusedRequests.isEmpty)
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        // Показан последний результат окна.
        #expect(await h.states == [Self.unavailable(.timedOut, h.wall(9.499))])
    }

    @Test func startupRetryWhoseWindowEndsBeforeItIsAdmittedLeavesTheScheduleUnchanged() async throws {
        // То же, но граница пройдена позже: планировщик уже прочитал время начала
        // (9,999 с) и запрашивает допуск, когда часы показывают 10,001 с.
        let h = Harness()
        #expect(await h.startProcess([Harness.http]))
        h.clock.move(by: .milliseconds(9499))
        h.clock.fire(at: h.start.advanced(by: .seconds(5)))
        #expect(await Self.next(h, at: 9999))
        #expect(await h.settles(pending: 0))
        h.clock.move(by: .milliseconds(500))
        h.points.onPoint { point in
            if point == .launching { h.clock.move(by: .milliseconds(2)) }
        }

        h.clock.fire(at: h.start.advanced(by: .milliseconds(9999)))
        #expect(await h.settles(pending: 0))
        h.points.onPoint(nil)

        // Допуска нет: проверка не начата, расписание не сдвинуто — следующая на 60,000 с.
        #expect(await h.scheduler.schedule.nextStart == h.start.advanced(by: .seconds(60)))
        #expect(h.clock.pendingDeadlines == [h.start.advanced(by: .seconds(60))])
        #expect(await h.scheduler.run == nil)
        #expect(h.probe.requests.count == 1 && h.probe.refusedRequests.isEmpty)
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        #expect(await h.states == [Self.unavailable(.timedOut, h.wall(9.499))])
    }

    @Test func runningAppliedJustBeforeTheEndOfTheWindowWhoseFirstCheckIsAdmittedAfterItIsCheckedWithoutAWindow() async {
        // `Running` записан на 0 с, планировщик применил его на 9,999 с, а допуск
        // первой проверки запрошен уже на 10,001 с: окна нет, проверка — обычная.
        let h = Harness()
        h.scheduler.recordSupervisorStatus(Harness.status(.running))
        h.clock.move(by: .milliseconds(9999))
        // Сдвиг — один раз: перед допуском первой, стартовой проверки.
        let moved = Flag()
        h.points.onPoint { point in
            guard point == .launching, !moved.isSet else { return }
            moved.set()
            h.clock.move(by: .milliseconds(2))
        }
        await h.scheduler.applySupervisorStatus()
        h.points.onPoint(nil)

        #expect(await h.pending(2))
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        #expect(await h.scheduler.run?.deadline == h.start.advanced(by: .milliseconds(15_001)))
        // Неудача показана сразу, повторов нет, следующая — через период от начала этой.
        h.completeBoth(Harness.refused)
        // Календарное время — по самим часам: 9,999 + 0,002 в `Double` не равно 10,001.
        let at = h.clock.wallTime()
        #expect(await h.reaches([Self.unavailable(.connectionFailed, at), Self.unavailable(.connectionFailed, at)]))
        #expect(await h.scheduler.schedule.nextStart == h.start.advanced(by: .milliseconds(70_001)))
    }

    @Test func checkNowAfterTheWindowDoesNotJoinTheStartupCheckThatOutlivedIt() async throws {
        let h = try #require(await Self.thirdStartupCheckRunning())
        let windowEnd = h.start.advanced(by: .seconds(10))

        // Отметка 10,001 с: обработчик конца окна ещё не получил исполнения.
        h.clock.move(by: .milliseconds(3501))
        #expect(await h.scheduler.checkNow() == .accepted)

        // Стартовую проверку отменил конец окна; ручная — новая, со своим сроком.
        #expect(await h.pending(1))
        #expect(h.probe.requests.count == 4)
        #expect(await h.scheduler.run?.trigger == .manual)
        #expect(await h.scheduler.run?.deadline == h.start.advanced(by: .milliseconds(15_001)))
        // Отменены запросы второй проверки (по сроку) и третьей (концом окна).
        #expect(h.probe.cancelledRequests.count == 2)
        #expect(await h.states == [Self.unavailable(.timedOut, h.wall(5.5))])

        // Опоздавший обработчик конца окна ничего не меняет.
        h.clock.fire(at: windowEnd)
        #expect(await h.settles(pending: 1))
        #expect(await h.scheduler.run?.trigger == .manual)
        h.complete(Harness.httpPort, .success)
        #expect(await h.reaches([.available(at: h.wall(10.001))]))
    }

    @Test func startupWindowIsCountedFromThePublicationOfRunningNotFromItsApplication() async {
        let h = Harness()
        // Супервизор сообщил `Running`; планировщик применил состояние через 4 секунды.
        h.scheduler.recordSupervisorStatus(Harness.status(.running))
        h.clock.move(by: .seconds(4))
        await h.scheduler.applySupervisorStatus()

        #expect(await h.pending(2))
        #expect(await h.scheduler.schedule.startupWindowEnd == h.start.advanced(by: .seconds(10)))
        #expect(h.clock.pendingDeadlines.contains(h.start.advanced(by: .seconds(10))))
    }

    @Test func runningAppliedAfterTheWindowIsCheckedAtOnceAndWithoutAWindow() async {
        let h = Harness()
        // Планировщик применил `Running` через 11 секунд: стартовое окно уже прошло.
        h.scheduler.recordSupervisorStatus(Harness.status(.running))
        h.clock.move(by: .seconds(11))
        await h.scheduler.applySupervisorStatus()

        #expect(await h.pending(2))
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        // Окна нет: неуспешный результат показан сразу, стартового повтора нет.
        h.completeBoth(Harness.refused)
        #expect(await h.reaches([Self.unavailable(.connectionFailed, h.wall(11)), Self.unavailable(.connectionFailed, h.wall(11))]))
        let periodic = h.start.advanced(by: .seconds(71))
        #expect(await h.scheduler.schedule.nextStart == periodic)
        #expect(h.clock.pendingDeadlines == [periodic])
    }

    // MARK: - Состояние супервизора и планировщик (FR-028, FR-069)

    /// Процесс экземпляра работает, идёт первая проверка двух прокси.
    static func following(_ h: Harness) async -> Bool {
        await h.scheduler.supervisorChanged(Harness.status(.running))
        return await h.pending(2)
    }

    @Test func stopThatFailsAtOnceInvalidatesTheCheckAndTheSameProcessIsCheckedAnew() async {
        let h = Harness()
        #expect(await Self.following(h))
        let window = await h.scheduler.schedule.startupWindowEnd
        #expect(window != nil)

        // Остановка не удалась сразу: Stopping и снова Running того же экземпляра
        // опубликованы раньше, чем планировщик применил первое.
        h.scheduler.recordSupervisorStatus(Harness.status(.stopping))
        h.scheduler.recordSupervisorStatus(Harness.status(.running, notice: .stopFailed))

        await h.scheduler.applySupervisorStatus()
        // Запросы прежней проверки отменены, когда планировщик применил состояние.
        #expect(h.probe.cancelledRequests.count == 2)

        // Тот же процесс проверяется заново и сразу; стартового окна нет: запуска не было.
        #expect(await h.pending(2))
        #expect(h.probe.requests.count == 4)
        #expect(await h.states == [.checking, .checking])
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        h.completeBoth(Harness.refused)
        #expect(await h.reaches([Self.unavailable(.connectionFailed, h.wall(0)), Self.unavailable(.connectionFailed, h.wall(0))]))
    }

    @Test func answerOfTheInvalidatedCheckIsNotAcceptedAfterTheSameProcessReturns() async {
        // Проба, не замечающая отмену: ответ прежней проверки приходит после возврата процесса.
        let late = LateProbe()
        let points = Harness.Points()
        let scheduler = CheckScheduler(
            probe: late, clock: FakeClock(), logStore: FakeLogStore(), checkURL: Harness.checkURL, observing: { points.reached($0) })
        await scheduler.supervisorChanged(Harness.status(.running, endpoints: [Harness.http]))
        await late.waitForCalls(1)

        scheduler.recordSupervisorStatus(Harness.status(.stopping, endpoints: [Harness.http]))
        scheduler.recordSupervisorStatus(Harness.status(.running, endpoints: [Harness.http], notice: .stopFailed))
        late.answer(call: 0, .success)
        // Планировщик обработал ответ: это подтверждено, а не предположено по времени.
        #expect(await points.handles(1))

        // Прежний ответ отброшен; идёт новая проверка.
        await late.waitForCalls(2)
        #expect(late.requests.count == 2)
        #expect(await scheduler.proxies.map(\.state) == [.checking])
    }

    @Test func noRequestStartsAfterTheProcessLeftRunningEvenIfTheSchedulerLagsBehind() async {
        let h = Harness()
        #expect(await Self.following(h))
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(0)), .available(at: h.wall(0))]))

        // Остановка началась; планировщик ещё не применил состояние, а срок плановой проверки наступил.
        h.scheduler.recordSupervisorStatus(Harness.status(.stopping))
        h.advance(.seconds(60))

        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 2)
        #expect(await h.states.isEmpty)
        #expect(h.clock.pendingTimerCount == 0)
    }

    @Test func checkNowStartsNoRequestAfterTheProcessLeftRunning() async {
        let h = Harness()
        #expect(await Self.following(h))
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(0)), .available(at: h.wall(0))]))

        h.scheduler.recordSupervisorStatus(Harness.status(.stopping))

        #expect(await h.scheduler.checkNow() == .rejected)
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 2)
    }

    @Test func noResultIsPublishedAfterTheProcessLeftRunning() async {
        let late = LateProbe()
        let published = Mutex<[[ConnectivityState]]>([])
        let points = Harness.Points()
        let scheduler = CheckScheduler(
            probe: late, clock: FakeClock(), logStore: FakeLogStore(), checkURL: Harness.checkURL,
            onChange: { snapshot in published.withLock { $0.append(snapshot.proxies.map(\.state)) } }, observing: { points.reached($0) })
        await scheduler.supervisorChanged(Harness.status(.running, endpoints: [Harness.http]))
        await late.waitForCalls(1)

        // Остановка началась; ответ проверки приходит раньше, чем планировщик применил состояние.
        scheduler.recordSupervisorStatus(Harness.status(.stopping, endpoints: [Harness.http]))
        late.answer(call: 0, .success)
        #expect(await points.handles(1))

        #expect(await scheduler.proxies.isEmpty)
        #expect(published.withLock { $0 } == [[.checking], []])
    }

    @Test func newInstanceGetsItsOwnStartupWindowAndThePreviousRequestsAreCancelled() async {
        let h = Harness()
        #expect(await Self.following(h))
        let other = "6F1B2C3D-0000-4000-8000-00000000B002"

        // Перезапуск: прежний экземпляр остановлен, новый запущен.
        h.scheduler.recordSupervisorStatus(Harness.status(.stopping))
        h.scheduler.recordSupervisorStatus(Harness.status(.starting))
        h.scheduler.recordSupervisorStatus(Harness.status(.running, marker: other))
        await h.scheduler.applySupervisorStatus()

        #expect(h.probe.cancelledRequests.count == 2)
        #expect(await h.pending(2))
        #expect(h.probe.requests.count == 4)
        #expect(await h.scheduler.schedule.startupWindowEnd == h.start.advanced(by: .seconds(10)))
        #expect(await h.scheduler.connectivity.instance == other)
    }

    @Test func preparationOfARestartDoesNotInterruptTheChecksOfTheRunningProcess() async {
        // Пока идёт подготовка перезапуска, прежний процесс работает и показан `Running`:
        // FR-028 запрещает проверки, только пока процесс не запущен.
        let h = Harness()
        #expect(await Self.following(h))

        await h.scheduler.supervisorChanged(Harness.status(.running, preparingRestart: true))
        await h.scheduler.supervisorChanged(Harness.status(.running, notice: .stopFailed))

        #expect(h.probe.cancelledRequests.isEmpty)
        #expect(await h.settles(pending: 2))
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(0)), .available(at: h.wall(0))]))
    }

    @Test func publishedStatusRevokesTheCheckBeforeTheCallReturnsAndItsRequestsAreCancelledAfterwards() async {
        // Вход, которым пользуется приложение: запись и отзыв допуска — в самом
        // вызове; применение и отмена начатых запросов — следом, в планировщике.
        let h = Harness()
        #expect(await Self.following(h))
        let run = await h.scheduler.run

        h.scheduler.supervisorStatusPublished(Harness.status(.stopping))

        #expect(await h.eventually { h.probe.cancelledRequests.count == 2 })
        #expect(await h.eventually { await h.states.isEmpty })
        #expect(await h.scheduler.run == nil && run != nil)
        #expect(h.clock.pendingTimerCount == 0)
        // Отменённая проверка записи в логе не оставила.
        #expect(await h.settles(pending: 0))
        #expect(h.logTexts.isEmpty)
    }

    // MARK: - Допуск к соединению и фиксация результата (FR-028, FR-052, FR-069)

    /// Признак, который выставляет один поток и ждёт другой.
    final class Flag: Sendable {
        private let value = Mutex(false)
        func set() { value.withLock { $0 = true } }
        var isSet: Bool { value.withLock { $0 } }
    }

    @Test func requestThatGetsToRunAfterTheProcessLeftRunningStartsNoConnectionEvenWhileTheFirstIsBeingCancelled() async {
        let h = Harness()
        // Запрос ко второму прокси получил допуск проверки, но его задача удержана перед стартом соединения.
        let secondReached = Flag()
        let secondMayStart = DispatchSemaphore(value: 0)
        h.probe.beforeStart { request in
            guard request.proxyPort == Harness.socksPort else { return }
            secondReached.set()
            secondMayStart.wait()
        }
        await h.scheduler.supervisorChanged(Harness.status(.running))
        #expect(await h.eventually { h.probe.pendingRequests.count == 1 && secondReached.isSet })

        // Остановка. Отмена первого, уже начатого, запроса удержана в её обработчике.
        let cancelEntered = Flag()
        let cancelMayProceed = DispatchSemaphore(value: 0)
        h.probe.onCancel { request in
            guard request.proxyPort == Harness.httpPort else { return }
            cancelEntered.set()
            cancelMayProceed.wait()
        }
        h.scheduler.supervisorStatusPublished(Harness.status(.stopping))
        #expect(await h.eventually { cancelEntered.isSet })

        // Задача второго запроса получает исполнение, пока первый ещё отменяется.
        secondMayStart.signal()
        #expect(await h.eventually { h.probe.refusedRequests.count == 1 })
        cancelMayProceed.signal()

        // Соединение начал только первый запрос: допуск отозван самой записью состояния.
        #expect(h.probe.requests.map(\.proxyPort) == [Harness.httpPort])
        #expect(await h.settles(pending: 0))
        #expect(await h.states.isEmpty)
    }

    @Test func checkNowIsRejectedWhenTheProcessLeavesRunningBeforeTheCheckIsAdmitted() async {
        let h = Harness()
        #expect(await Self.following(h))
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(0)), .available(at: h.wall(0))]))

        // Остановка началась между входом команды в планировщик и допуском новой проверки.
        h.points.onPoint { point in
            if point == .launching { h.scheduler.recordSupervisorStatus(Harness.status(.stopping)) }
        }

        // Запрос не ушёл — команда не принята.
        #expect(await h.scheduler.checkNow() == .rejected)
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 2)
        #expect(await h.scheduler.run == nil)
    }

    // MARK: - Check Now во время подготовки перезапуска (FR-011)

    @Test func checkNowExecutedAfterThePreparationOfARestartWasPublishedIsRejected() async {
        let h = Harness()
        #expect(await Self.following(h))
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(0)), .available(at: h.wall(0))]))

        // Команда нажата в стабильном `Running`, а исполняется отложенно: подготовка
        // перезапуска опубликована между входом команды в планировщик и допуском проверки.
        h.points.onPoint { point in
            if point == .launching { h.scheduler.recordSupervisorStatus(Harness.status(.running, preparingRestart: true)) }
        }

        #expect(await h.scheduler.checkNow() == .rejected)
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 2)
        #expect(await h.scheduler.run == nil)
    }

    @Test func checkNowDoesNotJoinARunningCheckWhileARestartIsBeingPrepared() async {
        let h = Harness()
        #expect(await Self.following(h))

        // Подготовка перезапуска опубликована, когда команда уже решила присоединиться к идущей проверке.
        h.points.onPoint { point in
            if point == .joining { h.scheduler.recordSupervisorStatus(Harness.status(.running, preparingRestart: true)) }
        }

        #expect(await h.scheduler.checkNow() == .rejected)
        #expect(await h.scheduler.run?.manualJoined == false)
        // Автоматическая проверка идёт дальше: её подготовка перезапуска не прерывает.
        #expect(h.probe.cancelledRequests.isEmpty)
        #expect(await h.settles(pending: 2))
        h.points.onPoint(nil)
    }

    @Test func automaticChecksContinueAndCheckNowIsAcceptedAgainOnceThePreparationEnds() async {
        let h = Harness()
        #expect(await Self.following(h))
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(0)), .available(at: h.wall(0))]))
        await h.scheduler.supervisorChanged(Harness.status(.running, preparingRestart: true))
        #expect(await h.scheduler.checkNow() == .rejected)

        // Плановая проверка во время подготовки начинается как обычно.
        h.advance(.seconds(60))
        #expect(await h.pending(2))
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(60)), .available(at: h.wall(60))]))

        // Перезапуск не удался, тот же процесс работает: команда снова принимается.
        await h.scheduler.supervisorChanged(Harness.status(.running, notice: .stopFailed))
        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.pending(2))
    }

    @Test func checkNowJoinsOnlyACheckThatIsStillAdmitted() async {
        let h = Harness()
        #expect(await Self.following(h))
        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.scheduler.run?.manualJoined == true)

        // Процесс вышел из `Running`: присоединяться не к чему, команда не принята.
        h.scheduler.recordSupervisorStatus(Harness.status(.stopping))
        #expect(await h.scheduler.checkNow() == .rejected)
        #expect(h.probe.requests.count == 2)
    }

    @Test func failureIsNotLoggedWhenTheProcessLeavesRunningBeforeTheResultIsCommitted() async {
        let h = Harness()
        #expect(await Self.following(h))

        // Остановка началась, когда планировщик уже обрабатывал последний ответ, но ещё не зафиксировал результат.
        h.points.onPoint { point in
            if point == .committing { h.scheduler.recordSupervisorStatus(Harness.status(.stopping)) }
        }
        h.completeBoth(Harness.refused)

        #expect(await h.settles(pending: 0))
        // Отменённая проверка не оставила ни записи, ни результата.
        #expect(h.logTexts.isEmpty)
        #expect(await h.states.isEmpty)
        #expect(h.publications.all.map { $0.map(\.state) } == [[.checking, .checking], []])
    }

    /// Хранилище логов, которое перед первой записью сообщает планировщику об остановке процесса.
    final class StoppingLogStore: LogStore {
        let log = FakeLogStore()
        let onFirstMessage = Mutex<(@Sendable () -> Void)?>(nil)

        func appendOutputLine(_ line: Data, receivedAt: Date) { log.appendOutputLine(line, receivedAt: receivedAt) }

        func appendMessage(_ message: DiagnosticMessage, createdAt: Date) {
            let action = onFirstMessage.withLock { action -> (@Sendable () -> Void)? in
                defer { action = nil }
                return action
            }
            action?()
            log.appendMessage(message, createdAt: createdAt)
        }

        func latestRecords(limit: Int) -> [StoredLogRecord] { log.latestRecords(limit: limit) }
    }

    @Test func resultCommittedJustBeforeTheProcessLeavesRunningStaysInTheLog() async {
        // Взятый под управление процесс: окна нет, неудача публикуется сразу.
        let store = StoppingLogStore()
        let h = Harness(logStore: store)
        await h.scheduler.supervisorChanged(Harness.status(.running, origin: .adopted))
        #expect(await h.pending(2))

        // Остановка началась сразу после фиксации результата: он был действителен в момент решения.
        store.onFirstMessage.withLock { $0 = { h.scheduler.recordSupervisorStatus(Harness.status(.stopping)) } }
        h.completeBoth(Harness.refused)
        #expect(await h.settles(pending: 0))

        #expect(store.log.allRecords.count == 2)
        // Публикация несёт период, в котором результат получен: интерфейс, уже узнавший об остановке, её не покажет.
        let periods = h.publications.snapshots.map(\.period)
        #expect(periods.count == 2 && periods[0] == periods[1])
        // Следующий вход планировщика применяет остановку.
        await h.scheduler.applySupervisorStatus()
        #expect(await h.states.isEmpty)
    }

    @Test func startupRequestThatGetsToRunAfterTheWindowStartsNoConnection() async throws {
        // Стартовый повтор назначен на 9,9 с; окно кончается на 10-й.
        let h = try #require(await Self.retryPendingJustBeforeTheEndOfTheWindow())
        let reached = Flag()
        let mayStart = DispatchSemaphore(value: 0)
        h.probe.beforeStart { _ in
            // Удерживается только запрос повтора: он один.
            guard !reached.isSet else { return }
            reached.set()
            mayStart.wait()
        }

        // Повтор начат в окне, но задача его запроса получает исполнение уже за границей.
        h.advance(.seconds(2))
        #expect(await h.eventually { reached.isSet })
        h.clock.move(by: .milliseconds(101))
        mayStart.signal()

        // Соединение не начато; проверку отменил конец окна; показан последний результат окна.
        #expect(await h.eventually { h.probe.refusedRequests.count == 1 })
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 3)
        #expect(await h.states == [Self.unavailable(.connectionFailed, h.wall(7.9))])
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        // Плановая проверка — через период от начала последней начатой: 9,9 с + 60 с.
        #expect(await h.scheduler.schedule.nextStart == h.start.advanced(by: .milliseconds(69_900)))
    }

    // MARK: - Период работы в публикациях (FR-023, FR-069)

    @Test func publicationsCarryThePeriodThatTheSupervisorStatusWasGiven() async {
        let h = Harness()
        let running = h.scheduler.supervisorStatusPublished(Harness.status(.running))
        #expect(await h.pending(2))
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(0)), .available(at: h.wall(0))]))
        // Состояние того же периода: подготовка перезапуска период не меняет.
        #expect(h.scheduler.supervisorStatusPublished(Harness.status(.running, preparingRestart: true)) == running)

        let stopping = h.scheduler.supervisorStatusPublished(Harness.status(.stopping))
        #expect(await h.eventually { await h.states.isEmpty })

        #expect(stopping != running)
        // Публикации одного периода идут в порядке событий и несут его метку.
        #expect(h.publications.snapshots.map(\.period) == [running, running, stopping])
        #expect(h.publications.all.map { $0.map(\.state) } == [
            [.checking, .checking], [.available(at: h.wall(0)), .available(at: h.wall(0))], [],
        ])
    }

    @Test func supervisorPublishesStoppingBeforeItSendsTheSignal() async {
        // Синхронность на стороне производителя: к моменту отправки сигнала состояние уже опубликовано.
        let h = await RestartSequenceTests.running()
        let seen = Mutex<[ProcessState]>([])
        h.sender.onSend { [launcher = h.launcher, statuses = h.statuses] sent in
            seen.withLock { $0.append(statuses.all.last?.process ?? .stopped) }
            // «Процесс» завершается по сигналу, как в остальных тестах остановки.
            if sent.signal == .interrupt { launcher.terminate(pid: sent.token.pid, with: .exited(code: 0)) }
        }

        _ = await h.supervisor.stop()

        #expect(seen.withLock { $0.first } == .stopping)
    }
}
