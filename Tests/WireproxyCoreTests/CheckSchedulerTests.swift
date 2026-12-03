import Foundation
import Testing
import TestSupport
import Synchronization
import WireproxyCore

/// Расписание проверок соединения на подставных часах (R-12, TR-008, SC-021;
/// data-model.md `CheckRun.generation`, `CheckRun.trigger`, `CheckRun.manualJoined`,
/// `CheckRun.deadline`, `CheckSchedule.generation`, `CheckSchedule.startupWindowEnd`,
/// `CheckSchedule.publishedInWindow`, `CheckSchedule.lastResult`, `CheckSchedule.nextStart`).
@Suite struct CheckSchedulerTests {
    typealias Harness = SchedulerHarness

    static let checking: [ConnectivityState] = [.checking, .checking]

    static func unavailable(_ reason: CheckFailureReason, _ date: Date) -> ConnectivityState { .unavailable(reason: reason, at: date) }

    // MARK: - Запуск процесса

    @Test func startOfTheProcessBeginsTheFirstCheckAtOnce() async {
        let h = Harness()
        #expect(await h.states.isEmpty)

        #expect(await h.startProcess())

        // Проверка инициирована, результата ещё нет: `Checking…` (US2-17).
        #expect(await h.states == Self.checking)
        #expect(await h.scheduler.proxies.map(\.port) == [Harness.httpPort, Harness.socksPort])
        // По запросу на каждый прокси: адрес и учётные данные работающего экземпляра (FR-067).
        #expect(
            h.probe.requests == [
                ProbeRequest(
                    proxyKind: .http, proxyHost: "127.0.0.1", proxyPort: Harness.httpPort, credentials: nil, checkURL: Harness.checkURL,
                    deadline: h.start.advanced(by: .seconds(5))),
                ProbeRequest(
                    proxyKind: .socks5, proxyHost: "127.0.0.1", proxyPort: Harness.socksPort, credentials: Harness.credentials,
                    checkURL: Harness.checkURL, deadline: h.start.advanced(by: .seconds(5))),
            ])
        let run = await h.scheduler.run
        #expect(run?.trigger == .startup && run?.manualJoined == false)
        #expect(run?.deadline == h.start.advanced(by: .seconds(5)))
        let schedule = await h.scheduler.schedule
        #expect(schedule.startupWindowEnd == h.start.advanced(by: .seconds(10)))
        #expect(schedule.generation == run?.generation)
    }

    @Test func successfulCheckIsPublishedAtOnceAndIsNotRepeatedInTheWindow() async {
        let h = Harness()
        #expect(await h.startProcess())
        h.advance(.seconds(1))
        h.complete(Harness.httpPort, .success)
        // Проверка — один запуск по всем прокси: результат публикуется по её окончании.
        #expect(await h.settles(pending: 1))
        #expect(await h.states == Self.checking)
        h.complete(Harness.socksPort, .success)

        #expect(await h.reaches([.available(at: h.wall(1)), .available(at: h.wall(1))]))
        #expect(await h.scheduler.run == nil)
        // Повторов в окне нет; следующая проверка — через 60 секунд от начала этой.
        h.advance(.seconds(9))
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 2)
        #expect(await h.scheduler.schedule.nextStart == h.start.advanced(by: .seconds(60)))
        #expect(h.logTexts.isEmpty)
    }

    @Test func failedStartupCheckIsRepeatedAndKeepsCheckingUntilTheFirstSuccess() async {
        let h = Harness()
        #expect(await h.startProcess())
        h.completeBoth(Harness.refused)
        // Неудача в окне не опубликована: `Checking…` (FR-027, US2-25).
        #expect(await h.eventually { await h.scheduler.run == nil })
        #expect(await h.states == Self.checking)
        #expect(await h.scheduler.schedule.lastResult?.count == 2)

        // Повторы через 0,5, 1 и 2 секунды после завершения предыдущей проверки.
        h.advance(.milliseconds(499))
        #expect(await h.settles(pending: 0))
        h.advance(.milliseconds(1))
        #expect(await h.pending(2))
        h.completeBoth(Harness.refused)
        #expect(await h.eventually { await h.scheduler.run == nil })
        h.advance(.milliseconds(999))
        #expect(await h.settles(pending: 0))
        h.advance(.milliseconds(1))
        #expect(await h.pending(2))
        h.completeBoth(Harness.refused)
        #expect(await h.eventually { await h.scheduler.run == nil })
        #expect(await h.states == Self.checking)
        h.advance(.milliseconds(1999))
        #expect(await h.settles(pending: 0))
        h.advance(.milliseconds(1))
        #expect(await h.pending(2))

        // Успех показан сразу, повторы прекращены.
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(3.5)), .available(at: h.wall(3.5))]))
        h.advance(.seconds(6))
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 8)
        // Каждая неудачная проверка записана в лог, хотя и не опубликована (FR-052).
        #expect(h.logTexts.count == 6)
        #expect(h.logTexts.first == "HTTP proxy 127.0.0.1:18088: Connection failed. Check target: www.gstatic.com:443. Error: POSIX 61.")
    }

    /// Доводит стартовое окно до проверки, начатой на 9,5-й секунде: все прежние неудачны.
    static func checkStartedAtNinePointFive(_ h: Harness) async {
        #expect(await h.startProcess())
        // Проверки начинаются на 0; 0,5; 1,5; 3,5; 5,5; 7,5 и 9,5-й секундах.
        for delay in [500, 1000, 2000, 2000, 2000, 2000] {
            h.completeBoth(Harness.timedOut)
            #expect(await h.eventually { await h.scheduler.run == nil })
            h.advance(.milliseconds(delay))
            #expect(await h.pending(2))
        }
        #expect(h.elapsed == 9.5)
        #expect(await h.states == Self.checking)
    }

    @Test func endOfTheWindowCancelsTheStartupCheckAndShowsTheLastResult() async {
        let h = Harness()
        await Self.checkStartedAtNinePointFive(h)

        h.advance(.milliseconds(500))

        // Проверка отменена без результата; показан последний полученный результат (US2-31).
        let last = Self.unavailable(.timedOut, h.wall(7.5))
        #expect(await h.reaches([last, last]))
        #expect(await h.scheduler.run == nil)
        #expect(h.probe.cancelledRequests.count == 2)
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        // Повторов больше нет; следующая проверка — периодическая.
        h.advance(.seconds(30))
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 14)
        #expect(await h.scheduler.schedule.nextStart == h.start.advanced(by: .milliseconds(69_500)))
        // Отменённая проверка результата не дала: записи о ней в логе нет.
        #expect(h.logTexts.count == 12)
    }

    @Test func checkJoinedByCheckNowIsNotCancelledAtTheEndOfTheWindow() async {
        let h = Harness()
        await Self.checkStartedAtNinePointFive(h)
        h.advance(.milliseconds(300))

        // Check Now на 9,8-й секунде: вторая проверка не начинается (FR-068, US2-32).
        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.scheduler.run?.manualJoined == true)
        #expect(h.probe.requests.count == 14)

        h.advance(.milliseconds(200))
        #expect(await h.settles(pending: 2))
        #expect(await h.states == Self.checking)
        #expect(h.probe.cancelledRequests.isEmpty)

        // Срок проверки прежний — 14,5-я секунда: результат с причиной показан.
        h.advance(.milliseconds(4499))
        #expect(await h.settles(pending: 2))
        h.advance(.milliseconds(1))
        let timedOut = Self.unavailable(.timedOut, h.wall(14.5))
        #expect(await h.reaches([timedOut, timedOut]))
        // Новых стартовых повторов нет.
        h.advance(.seconds(20))
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 14)
    }

    @Test func endOfTheWindowCancelsOnlyAStartupCheck() async throws {
        // Адрес проверки изменён в стартовом окне: идёт проверка по новому адресу.
        let h = Harness()
        #expect(await h.startAvailable())
        h.advance(.milliseconds(9500))
        await h.scheduler.checkURLChanged(try #require(URL(string: "https://check.example.com/status")))
        #expect(await h.pending(2))
        #expect(await h.scheduler.run?.trigger == .addressChange)

        // Конец окна отменяет только стартовую проверку: эта продолжается до своего срока.
        h.advance(.milliseconds(500))
        #expect(await h.settles(pending: 2))
        #expect(h.probe.cancelledRequests.isEmpty)
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(10)), .available(at: h.wall(10))]))
    }

    @Test func timersThatFireTogetherDoNotCancelThePeriodicCheck() async {
        // Часы сдвинуты сразу на минуту: конец окна и периодическая проверка наступают вместе.
        for _ in 0..<20 {
            let h = Harness()
            #expect(await h.startAvailable())
            h.advance(.seconds(60))
            #expect(await h.pending(2))
            #expect(h.probe.cancelledRequests.isEmpty)
            await h.scheduler.processStopped()
        }
    }

    // MARK: - Ручная проверка

    @Test func checkNowInTheWindowPublishesAnyResultAndLaterRepeatsDoNotReturnToChecking() async {
        let h = Harness()
        #expect(await h.startProcess())
        h.completeBoth(Harness.refused)
        #expect(await h.eventually { await h.scheduler.run == nil })
        h.advance(.milliseconds(200))

        // Проверка не выполняется: ручная начинается сразу.
        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.pending(2))
        #expect(await h.scheduler.run?.trigger == .manual)
        h.advance(.seconds(1))
        h.completeBoth(Harness.refused)
        let failed = Self.unavailable(.connectionFailed, h.wall(1.2))
        #expect(await h.reaches([failed, failed]))

        // Стартовый повтор — через секунду после второй неуспешной проверки. Он
        // идёт, но состояние к `Checking…` не возвращается (US2-30).
        h.advance(.milliseconds(999))
        #expect(await h.settles(pending: 0))
        h.advance(.milliseconds(1))
        #expect(await h.pending(2))
        #expect(await h.scheduler.run?.trigger == .startup)
        #expect(await h.states == [failed, failed])
        h.completeBoth(.success)
        #expect(await h.reaches([.available(at: h.wall(2.2)), .available(at: h.wall(2.2))]))
    }

    @Test func checkNowJoinsTheRunningCheckInsteadOfStartingAnotherOne() async {
        let h = Harness()
        #expect(await h.startProcess())
        h.advance(.seconds(2))

        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.scheduler.checkNow() == .accepted)

        // Дублирующей проверки нет; срок — от начала выполняющейся (US2-18, US2-29).
        #expect(await h.settles(pending: 2))
        #expect(h.probe.requests.count == 2)
        #expect(await h.scheduler.run?.deadline == h.start.advanced(by: .seconds(5)))
        // Результат присоединённой проверки публикуется при любом исходе.
        h.complete(Harness.httpPort, .success)
        h.complete(Harness.socksPort, .failure(reason: .tlsError, systemErrorCode: -9808))
        #expect(await h.reaches([.available(at: h.wall(2)), Self.unavailable(.tlsError, h.wall(2))]))
        // Код ошибки TLS — код системы безопасности, а не код POSIX.
        #expect(h.logTexts == ["SOCKS5 proxy 127.0.0.1:11080: TLS error. Check target: www.gstatic.com:443. Error: OSStatus -9808."])
    }

    @Test func checkNowIsRejectedWhenTheProcessIsNotRunning() async {
        let h = Harness()
        #expect(await h.scheduler.checkNow() == .rejected)
        #expect(await h.startAvailable())
        await h.scheduler.processStopped()
        #expect(await h.scheduler.checkNow() == .rejected)
        #expect(h.probe.requests.count == 2)
    }

    // MARK: - Срок проверки

    @Test func silentProxiesTimeOutExactlyAtTheDeadline() async {
        let h = Harness()
        #expect(await h.startAvailable())
        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.pending(2))

        h.advance(.milliseconds(4999))
        #expect(await h.settles(pending: 2))
        #expect(await h.states == [.available(at: h.wall(0)), .available(at: h.wall(0))])
        h.advance(.milliseconds(1))

        // Оба прокси — `Connection timed out` ровно через 5 секунд (US2-19).
        let timedOut = Self.unavailable(.timedOut, h.wall(5))
        #expect(await h.reaches([timedOut, timedOut]))
        #expect(h.probe.cancelledRequests.count == 2)
        #expect(h.logTexts == [
            "HTTP proxy 127.0.0.1:18088: Connection timed out. Check target: www.gstatic.com:443.",
            "SOCKS5 proxy 127.0.0.1:11080: Connection timed out. Check target: www.gstatic.com:443.",
        ])
    }

    @Test func oneSilentProxyDoesNotHideTheAnswerOfTheOther() async {
        let h = Harness()
        #expect(await h.startAvailable())
        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.pending(2))
        h.advance(.seconds(1))
        h.complete(Harness.socksPort, .success)
        // Ответ учтён планировщиком раньше, чем наступит срок.
        #expect(await h.settles(pending: 1))
        h.advance(.seconds(4))

        // Какой именно прокси недоступен, видно по отдельности (US2-6).
        #expect(await h.reaches([Self.unavailable(.timedOut, h.wall(5)), .available(at: h.wall(5))]))
    }

    // MARK: - Периодические проверки

    @Test func lossOfTheConnectionIsPublishedExactlySixtyFiveSecondsAfterTheLastSuccess() async {
        let h = Harness()
        #expect(await h.startAvailable())
        // Прокси перестаёт отвечать сразу после успешной проверки.
        h.advance(.milliseconds(59_999))
        #expect(await h.settles(pending: 0))
        h.advance(.milliseconds(1))
        #expect(await h.pending(2))
        #expect(await h.scheduler.run?.trigger == .periodic)
        // Прежний результат остаётся показанным, пока нет нового.
        #expect(await h.states == [.available(at: h.wall(0)), .available(at: h.wall(0))])

        h.advance(.milliseconds(4999))
        #expect(await h.settles(pending: 2))
        h.advance(.milliseconds(1))

        let timedOut = Self.unavailable(.timedOut, h.wall(65))
        #expect(await h.reaches([timedOut, timedOut]))
        #expect(h.elapsed == 65)
    }

    @Test func tenMinutesGiveNoMoreThanTenPeriodicChecksAndNeverTwoAtOnce() async {
        let h = Harness()
        #expect(await h.startAvailable())
        var mostPending = 0
        for _ in 0..<600 {
            h.advance(.seconds(1))
            _ = await h.eventually { h.isQuiet }
            mostPending = max(mostPending, h.probe.pendingRequests.count)
            if h.probe.pendingRequests.count == 2 { h.completeBoth(.success) }
        }
        #expect(await h.eventually { await h.scheduler.run == nil })

        // Одна стартовая и десять периодических проверок — по запросу на прокси.
        #expect(h.probe.requests.count == 22)
        #expect(mostPending == 2)
        #expect(h.clock.pendingTimerCount == 1)
    }

    @Test func periodIsCountedFromTheStartOfTheLastCheckOfAnyKind() async {
        let h = Harness()
        #expect(await h.startAvailable())
        h.advance(.seconds(40))
        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.pending(2))
        h.completeBoth(.success)
        #expect(await h.pending(0))

        // Ручная проверка на 40-й секунде: периодическая — на 100-й, а не на 60-й.
        h.advance(.seconds(59))
        #expect(await h.settles(pending: 0))
        h.advance(.seconds(1))
        #expect(await h.pending(2))
        #expect(h.elapsed == 100)
    }

    /// Подтверждающий тест порядка подготовки замера T112 (quickstart.md, R-12).
    /// Не регрессия: поведение планировщика не менялось, тест закрепляет
    /// сочетание уже проверенных правил. Худший случай — первое нажатие
    /// присоединяется к идущей плановой проверке; через 6 секунд проверки в
    /// полёте нет, второе нажатие начинает новую ручную проверку, и следующая
    /// плановая — ровно через 60 секунд от второго нажатия.
    @Test func twoPressesSixSecondsApartStartANewCheckThatSetsTheNextPeriodicOne() async {
        let h = Harness()
        #expect(await h.startAvailable())
        // Плановая проверка на 60-й секунде идёт; первое нажатие на 61-й присоединяется к ней.
        h.advance(.seconds(60))
        #expect(await h.pending(2))
        #expect(await h.scheduler.run?.trigger == .periodic)
        h.advance(.seconds(1))
        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.scheduler.run?.manualJoined == true)
        #expect(h.probe.requests.count == 4)
        h.completeBoth(.success)
        #expect(await h.eventually { await h.scheduler.run == nil })
        #expect(await h.scheduler.schedule.nextStart == h.start.advanced(by: .seconds(120)))

        // Второе нажатие через 6 секунд: проверки в полёте нет — начинается новая.
        h.advance(.seconds(6))
        #expect(await h.scheduler.checkNow() == .accepted)
        #expect(await h.pending(2))
        #expect(await h.scheduler.run?.trigger == .manual)
        #expect(await h.scheduler.schedule.nextStart == h.start.advanced(by: .seconds(127)))
        h.completeBoth(.success)
        #expect(await h.eventually { await h.scheduler.run == nil })

        // До 127-й секунды проверок нет; на 127-й — плановая.
        h.advance(.milliseconds(59_999))
        #expect(await h.settles(pending: 0))
        h.advance(.milliseconds(1))
        #expect(await h.pending(2))
        #expect(await h.scheduler.run?.trigger == .periodic)
        #expect(h.elapsed == 127)
    }

    // MARK: - Выход из сна

    @Test func wakeMarksTheResultStaleAndChecksAgainInFiveSeconds() async {
        let h = Harness()
        #expect(await h.startAvailable())
        h.advance(.seconds(60))
        #expect(await h.pending(2))
        let before = await h.scheduler.schedule.generation

        await h.scheduler.systemDidWake()

        // Сразу `Checking…`; выполняющаяся проверка отменена (US2-21).
        #expect(await h.states == Self.checking)
        #expect(await h.scheduler.schedule.generation != before)
        #expect(await h.scheduler.run == nil)
        #expect(h.probe.cancelledRequests.count == 2)
        // Новая проверка — через 5 секунд после уведомления.
        h.advance(.milliseconds(4999))
        #expect(await h.settles(pending: 0))
        h.advance(.milliseconds(1))
        #expect(await h.pending(2))
        #expect(await h.scheduler.run?.trigger == .wake)
        // Неудача публикуется сразу, повторов нет: дальше — периодические проверки.
        h.completeBoth(Harness.refused)
        let failed = Self.unavailable(.connectionFailed, h.wall(65))
        #expect(await h.reaches([failed, failed]))
        h.advance(.seconds(59))
        #expect(await h.settles(pending: 0))
        h.advance(.seconds(1))
        #expect(await h.pending(2))
    }

    @Test func wakeInTheStartupWindowStopsTheRepeats() async {
        let h = Harness()
        #expect(await h.startProcess())
        h.completeBoth(Harness.refused)
        #expect(await h.eventually { await h.scheduler.run == nil })

        await h.scheduler.systemDidWake()

        #expect(await h.scheduler.schedule.startupWindowEnd == nil)
        // Повтор через 0,5 секунды не начинается; одна проверка — через 5 секунд.
        h.advance(.milliseconds(4999))
        #expect(await h.settles(pending: 0))
        h.advance(.milliseconds(1))
        #expect(await h.pending(2))
        h.completeBoth(Harness.refused)
        let failed = Self.unavailable(.connectionFailed, h.wall(5))
        #expect(await h.reaches([failed, failed]))
        h.advance(.seconds(10))
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 4)
    }

    @Test func wakeWithoutARunningProcessDoesNothing() async {
        let h = Harness()
        await h.scheduler.systemDidWake()
        h.advance(.seconds(120))

        // Ни проверок, ни обращений к пробе, ни таймеров (US2-20, FR-028).
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.isEmpty)
        #expect(h.clock.pendingTimerCount == 0)
        #expect(await h.states.isEmpty)
        #expect(h.publications.all.isEmpty)
    }

    // MARK: - Устаревшие результаты

    @Test func resultThatArrivesAfterTheStopIsDropped() async {
        let h = Harness()
        #expect(await h.startProcess())

        await h.scheduler.processStopped()

        // Состояния соединения нет: процесс не работает (US2-22).
        #expect(await h.states.isEmpty)
        #expect(h.probe.cancelledRequests.count == 2)
        #expect(h.clock.pendingTimerCount == 0)
        h.advance(.seconds(120))
        #expect(await h.settles(pending: 0))
        #expect(h.probe.requests.count == 2)
        #expect(h.logTexts.isEmpty)
    }

    @Test func resultOfThePreviousInstanceDoesNotReachTheNewOne() async {
        // Проба, не замечающая отмену: её поздний ответ приходит уже новому экземпляру.
        let late = LateProbe()
        let clock = FakeClock()
        let points = Harness.Points()
        let scheduler = CheckScheduler(
            probe: late, clock: clock, logStore: FakeLogStore(), checkURL: Harness.checkURL, observing: { points.reached($0) })
        await scheduler.processStarted([Harness.http])
        await late.waitForCalls(1)

        // Перезапуск: прежний экземпляр остановлен, новый запущен (US2-23).
        await scheduler.processStopped()
        await scheduler.processStarted([Harness.http])
        await late.waitForCalls(2)
        late.answer(call: 0, .success)
        // Планировщик обработал ответ: это подтверждено, а не предположено по времени.
        #expect(await points.handles(1))

        #expect(await scheduler.proxies.map(\.state) == [.checking])
        late.answer(call: 1, Harness.refused)
        #expect(await points.handles(2))
        // Ответ своей проверки принят: неудача в окне, состояние `Checking…`, результат запомнен.
        #expect(await scheduler.schedule.lastResult?.count == 1)
    }

    @Test func changeOfTheCheckAddressStartsACheckOfTheNewAddressAndDropsTheOldResult() async throws {
        let late = LateProbe()
        let clock = FakeClock()
        let points = Harness.Points()
        let scheduler = CheckScheduler(
            probe: late, clock: clock, logStore: FakeLogStore(), checkURL: Harness.checkURL, observing: { points.reached($0) })
        await scheduler.processAdopted([Harness.http])
        await late.waitForCalls(1)
        let before = await scheduler.schedule.generation
        let custom = try #require(URL(string: "https://check.example.com/status"))

        await scheduler.checkURLChanged(custom)

        // Новая метка, `Checking…`, проверка по новому адресу сразу (US2-24, FR-043).
        #expect(await scheduler.schedule.generation != before)
        #expect(await scheduler.proxies.map(\.state) == [.checking])
        await late.waitForCalls(2)
        #expect(await scheduler.run?.trigger == .addressChange)
        #expect(late.requests.map(\.checkURL) == [Harness.checkURL, custom])
        // Адрес пользователя: успешен любой код 2xx; адрес по умолчанию — только 204 (FR-022).
        #expect(late.requests.map(\.expectedResponse) == [.noContent, .anySuccess])
        late.answer(call: 0, Harness.refused)
        #expect(await points.handles(1))
        #expect(await scheduler.proxies.map(\.state) == [.checking])
        late.answer(call: 1, .success)
        #expect(await SchedulerHarness().eventually { await scheduler.proxies.map(\.state) == [.available(at: clock.wallTime())] })
    }

    // MARK: - Процесс, взятый под управление

    @Test func adoptedProcessIsCheckedAtOnceWithoutTheStartupWindow() async {
        let h = Harness()
        await h.scheduler.processAdopted([Harness.http, Harness.socks])
        #expect(await h.pending(2))
        #expect(await h.scheduler.run?.trigger == .adoption)
        #expect(await h.scheduler.schedule.startupWindowEnd == nil)

        // Неудача публикуется сразу; стартовых повторов нет.
        h.completeBoth(Harness.refused)
        let failed = Self.unavailable(.connectionFailed, h.wall(0))
        #expect(await h.reaches([failed, failed]))
        h.advance(.seconds(59))
        #expect(await h.settles(pending: 0))
        h.advance(.seconds(1))
        #expect(await h.pending(2))
    }

    // MARK: - Публикация

    @Test func everyChangeOfTheStateIsPublished() async {
        let h = Harness()
        #expect(await h.startAvailable())
        await h.scheduler.processStopped()

        #expect(h.publications.all.map { $0.map(\.state) } == [
            Self.checking, [.available(at: h.wall(0)), .available(at: h.wall(0))], [],
        ])
    }
}

/// Проба, которая не замечает отмену: отвечает, только когда скажет тест.
final class LateProbe: ConnectivityProbe {
    private struct State {
        var requests: [ProbeRequest] = []
        var continuations: [CheckedContinuation<ProbeOutcome, Never>?] = []
    }

    private let state = Mutex(State())

    var requests: [ProbeRequest] { state.withLock { $0.requests } }

    func check(_ request: ProbeRequest, permit: CheckPermit) async -> ProbeOutcome {
        await withCheckedContinuation { continuation in
            state.withLock {
                $0.requests.append(request)
                $0.continuations.append(continuation)
            }
        }
    }

    /// Ждёт, пока проба не будет вызвана `count` раз; не дольше трёх секунд.
    func waitForCalls(_ count: Int) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while state.withLock({ $0.continuations.count }) < count, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func answer(call index: Int, _ outcome: ProbeOutcome) {
        let continuation = state.withLock { state -> CheckedContinuation<ProbeOutcome, Never>? in
            guard state.continuations.indices.contains(index) else { return nil }
            defer { state.continuations[index] = nil }
            return state.continuations[index]
        }
        continuation?.resume(returning: outcome)
    }
}
