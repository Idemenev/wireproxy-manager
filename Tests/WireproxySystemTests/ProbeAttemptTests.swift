import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Одна проверка соединения (R-12, FR-026): старт соединения и задание итога
/// исключают друг друга; срок, отмена и допуск сверяются в самой точке
/// решения; соединение закрывается раньше, чем ожидающий получает итог.
/// Время в тестах — подставное: порядок событий задан явно.
@Suite struct ProbeAttemptTests {
    static let cancelled = ProbeOutcome.failure(reason: .connectionFailed, systemErrorCode: nil)
    static let timedOut = ProbeOutcome.failure(reason: .timedOut, systemErrorCode: nil)
    static let limit: Duration = .seconds(5)

    /// Проверка со сроком через 5 секунд по часам `clock`.
    static func attempt(_ clock: FakeClock = FakeClock(), onFinish: @escaping @Sendable (Bool) -> Void = { _ in }) -> ProbeAttempt {
        ProbeAttempt(deadline: clock.now().advanced(by: limit), now: { clock.now() }, onFinish: onFinish)
    }

    /// Барьер в задаче: она стоит, пока тест не отпустит.
    static func wait(for barrier: DispatchSemaphore) { barrier.wait() }

    /// Допуск, который не действует: отозван либо стартовое окно кончилось.
    static let refusing = CheckPermit { _ in false }

    /// Вызовы обработчика окончания: было ли начато соединение.
    final class Finishes: Sendable {
        private let calls = Mutex<[Bool]>([])
        func add(_ wasStarted: Bool) { calls.withLock { $0.append(wasStarted) } }
        var all: [Bool] { calls.withLock { $0 } }
    }

    /// Сохранено ли в проверке ожидание итога: ожидающий вызвал `wait` и ждёт.
    static func hasWaiter(_ attempt: ProbeAttempt) -> Bool {
        guard let value = attempt.storedState.first(where: { $0.name == "continuation" })?.value else { return false }
        let mirror = Mirror(reflecting: value)
        return mirror.displayStyle == .optional && !mirror.children.isEmpty
    }

    /// Ждёт, пока ожидание итога не будет сохранено; не дольше трёх секунд.
    static func waiterArrives(_ attempt: ProbeAttempt) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if hasWaiter(attempt) { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return hasWaiter(attempt)
    }

    @Test func connectionIsNotStartedAfterTheAttemptIsFinished() {
        // Отмена пришла раньше старта: соединения нет, закрывать нечего.
        let finishes = Finishes()
        let attempt = Self.attempt(onFinish: finishes.add)
        var started = false

        attempt.finish(Self.cancelled)
        attempt.begin(permit: .unrestricted) { started = true }

        #expect(!started)
        // Окончание всё равно сообщено, один раз: связи проверки освобождаются на любом пути.
        #expect(finishes.all == [false])
        #expect(attempt.outcome == Self.cancelled)
    }

    @Test func startedConnectionIsClosedExactlyOnce() {
        let finishes = Finishes()
        let attempt = Self.attempt(onFinish: finishes.add)
        var started = false

        attempt.begin(permit: .unrestricted) { started = true }
        #expect(started && finishes.all.isEmpty)
        attempt.finish(Self.timedOut)
        attempt.finish(.success)

        #expect(finishes.all == [true])
        // Итог задаётся один раз.
        #expect(attempt.outcome == Self.timedOut)
    }

    @Test func connectionIsNotStartedWhenTheDeadlineHasPassed() async {
        // Срок уже прошёл, а обработчик таймера ещё не получил исполнения: решение — в самом старте.
        let finishes = Finishes()
        let clock = FakeClock()
        let attempt = Self.attempt(clock, onFinish: finishes.add)
        let started = Mutex(false)
        clock.move(by: Self.limit)

        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<ProbeOutcome, Never>) in
            attempt.wait(continuation)
            attempt.begin(permit: .unrestricted) { started.withLock { $0 = true } }
            // Если итог не задан самим стартом, ожидание завершает тест — иным итогом.
            if attempt.outcome == nil { attempt.finish(.success) }
        }

        #expect(outcome == Self.timedOut)
        #expect(!started.withLock { $0 })
        #expect(finishes.all == [false])
        // Опоздавший обработчик таймера ничего не меняет.
        attempt.finish(Self.timedOut)
        #expect(finishes.all == [false])
    }

    @Test func connectionIsStartedWhenTheDeadlineHasNotPassed() {
        let finishes = Finishes()
        let clock = FakeClock()
        let attempt = Self.attempt(clock, onFinish: finishes.add)
        var started = false
        clock.move(by: Self.limit - .nanoseconds(1))

        attempt.begin(permit: .unrestricted) { started = true }

        #expect(started && attempt.outcome == nil && finishes.all.isEmpty)
    }

    // MARK: - Решения в самой точке: срок, отмена, допуск

    @Test(arguments: [Duration.zero, .milliseconds(1)])
    func answerChosenAtTheDeadlineOrLaterIsATimeoutWhateverArrived(late: Duration) {
        // Ответ пришёл до срока, а итог выбирается на сроке либо позже: поток с
        // ответом получил исполнение не сразу. Время сверяется при самом выборе.
        let clock = FakeClock()
        let attempt = Self.attempt(clock)
        attempt.begin(permit: .unrestricted) {}
        clock.move(by: Self.limit - .nanoseconds(1))
        // Здесь ответ «получен»: до срока — наносекунда.
        clock.move(by: .nanoseconds(1) + late)

        attempt.finish(.success)

        #expect(attempt.outcome == Self.timedOut)
    }

    @Test func answerChosenBeforeTheDeadlineIsKept() {
        let clock = FakeClock()
        let attempt = Self.attempt(clock)
        attempt.begin(permit: .unrestricted) {}
        clock.move(by: Self.limit - .nanoseconds(1))

        attempt.finish(.success)

        #expect(attempt.outcome == .success)
        // Обработчик срока, получивший исполнение позже, ничего не меняет.
        clock.move(by: .seconds(1))
        attempt.finish(Self.timedOut)
        #expect(attempt.outcome == .success)
    }

    @Test func connectionIsNotStartedWithoutThePermit() {
        // Допуск отозван — процесс вышел из `Running` — либо кончилось стартовое окно.
        let finishes = Finishes()
        let attempt = Self.attempt(onFinish: finishes.add)
        var started = false

        attempt.begin(permit: Self.refusing) { started = true }

        #expect(!started)
        #expect(attempt.outcome == Self.cancelled)
        #expect(finishes.all == [false])
    }

    @Test func connectionIsNotStartedWhenTheDeadlinePassesWhileTheStartWaitsForThePermit() {
        // Допуск выдаётся под блокировкой связи с супервизором; пока запрос её
        // ждал, срок прошёл. Срок сверяется непосредственно перед стартом, когда взяты обе блокировки.
        let finishes = Finishes()
        let clock = FakeClock()
        let attempt = Self.attempt(clock, onFinish: finishes.add)
        var started = false
        let slow = CheckPermit { start in
            clock.move(by: Self.limit)
            start(nil)
            return true
        }

        attempt.begin(permit: slow) { started = true }

        #expect(!started)
        #expect(attempt.outcome == Self.timedOut)
        #expect(finishes.all == [false])
    }

    @Test func connectionStartsAtTheMomentThatWasJudgedAgainstTheWindowAndTheDeadline() throws {
        // Окно кончается через 0,5 с, срок проверки — через 5 с. Допуск сверил
        // границу окна. Если после этого проба читает часы ещё раз, чтобы
        // сверить срок, время успевает уйти: здесь такое чтение само сдвигает
        // часы на 0,6 с — за границу окна, но до срока. Соединение не должно
        // начаться в момент, который с границей окна не сверялся.
        let clock = FakeClock()
        let origin = clock.now()
        let windowEnd = origin.advanced(by: .milliseconds(500))
        let gate = CheckGate(clock: clock)
        let permit = try #require(gate.launch(CheckGeneration(), for: nil, startNotAfter: windowEnd)?.permit)
        let attempt = ProbeAttempt(
            deadline: origin.advanced(by: .seconds(5)),
            now: {
                clock.move(by: .milliseconds(600))
                return clock.now()
            })
        var startedAt: MonotonicInstant?

        attempt.begin(permit: permit) { startedAt = clock.now() }

        // Время самого старта — то же, что сверено с обеими границами: до конца окна и до срока.
        #expect(startedAt == origin)
        if let startedAt { #expect(startedAt < windowEnd) }
    }

    @Test(arguments: [Duration.zero, .milliseconds(1)])
    func deadlineIsJudgedByTheReadingThatThePermitGives(late: Duration) {
        // Допуск решил по своему чтению часов; срок сверяется по нему же, а не по новому чтению.
        let clock = FakeClock()
        let attempt = Self.attempt(clock)
        let deadline = clock.now().advanced(by: Self.limit)
        var started = false

        attempt.begin(permit: CheckPermit { start in
            start(deadline.advanced(by: late))
            return true
        }) { started = true }

        #expect(!started)
        #expect(attempt.outcome == Self.timedOut)
    }

    @Test func connectionIsNotStartedWhenTheTaskIsCancelledWhileTheStartWaitsForThePermit() async {
        // То же с отменой: задача отменена, пока запрос ждал блокировку допуска.
        let finishes = Finishes()
        let attempt = Self.attempt(onFinish: finishes.add)
        let started = Mutex(false)
        let slow = CheckPermit { start in
            withUnsafeCurrentTask { $0?.cancel() }
            start(nil)
            return true
        }

        await Task { attempt.begin(permit: slow) { started.withLock { $0 = true } } }.value

        #expect(!started.withLock { $0 })
        #expect(attempt.outcome == Self.cancelled)
        #expect(finishes.all == [false])
    }

    @Test func connectionIsNotStartedWhenTheTaskIsCancelledAndItsCancelHandlerHasNotRunYet() async {
        // Задача проверки отменена, а её обработчик отмены ещё не дошёл до
        // проверки: он удержан. Старт видит отмену сам и соединения не начинает.
        let attempt = Self.attempt()
        let started = Mutex(false)
        let reachedStart = DispatchSemaphore(value: 0)
        let cancelHandlerEntered = DispatchSemaphore(value: 0)
        let startMayProceed = DispatchSemaphore(value: 0)
        let cancelHandlerMayProceed = DispatchSemaphore(value: 0)
        let startReturned = DispatchSemaphore(value: 0)
        let task = Task {
            await withTaskCancellationHandler {
                // Задача стоит перед самым стартом соединения.
                reachedStart.signal()
                Self.wait(for: startMayProceed)
                attempt.begin(permit: .unrestricted) { started.withLock { $0 = true } }
                startReturned.signal()
            } onCancel: {
                cancelHandlerEntered.signal()
                cancelHandlerMayProceed.wait()
                attempt.finish(Self.cancelled)
            }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Thread {
                reachedStart.wait()
                // Отмена: её обработчик вызван и удержан до конца старта.
                Thread { task.cancel() }.start()
                cancelHandlerEntered.wait()
                startMayProceed.signal()
                startReturned.wait()
                continuation.resume()
            }.start()
        }
        // Старт отработал, обработчик отмены до проверки ещё не дошёл.
        let wasStarted = started.withLock { $0 }
        let outcomeBeforeTheHandler = attempt.outcome
        cancelHandlerMayProceed.signal()
        await task.value

        #expect(!wasStarted)
        #expect(outcomeBeforeTheHandler == Self.cancelled)
    }

    /// События одной проверки в порядке, в котором она их вызвала. Оба
    /// записываются синхронно, в самих вызовах: порядок не зависит от того,
    /// когда задача ожидающего получит исполнение.
    final class Events: Sendable {
        private let log = Mutex<[String]>([])
        func add(_ event: String) { log.withLock { $0.append(event) } }
        var all: [String] { log.withLock { $0 } }

        /// Проверка, которая записывает окончание и выдачу итога.
        func attempt(whileFinishing: @escaping @Sendable () -> Void = {}) -> ProbeAttempt {
            ProbeAttempt(
                deadline: MonotonicInstant(nanoseconds: 2_000_000_000_000), now: { MonotonicInstant(nanoseconds: 1_000_000_000_000) },
                onFinish: { _ in
                    whileFinishing()
                    self.add("finished")
                },
                deliver: { continuation, outcome in
                    self.add("delivered")
                    continuation.resume(returning: outcome)
                })
        }
    }

    @Test func connectionIsClosedBeforeTheWaiterGetsTheOutcome() async {
        let events = Events()
        let attempt = events.attempt()
        attempt.begin(permit: .unrestricted) {}
        let waiter = Task { await withCheckedContinuation { attempt.wait($0) } }
        // Итог задаётся, когда ожидающий уже ждёт: это подтверждено, а не предположено по времени.
        #expect(await Self.waiterArrives(attempt))

        attempt.finish(Self.timedOut)

        // Сначала окончание — соединение закрыто, — затем выдача итога; каждое по одному разу.
        #expect(events.all == ["finished", "delivered"])
        #expect(await waiter.value == Self.timedOut)
    }

    @Test func waiterThatArrivesWhileTheAttemptIsFinishingGetsTheOutcomeOnlyAfterwards() async {
        // Срок сработал раньше, чем ожидающий встал: итог выбран, обработчик окончания ещё идёт.
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let events = Events()
        let attempt = events.attempt(whileFinishing: {
            entered.signal()
            proceed.wait()
        })
        attempt.begin(permit: .unrestricted) {}
        Thread { attempt.finish(Self.timedOut) }.start()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Thread {
                entered.wait()
                continuation.resume()
            }.start()
        }

        // Ожидающий приходит, пока обработчик окончания не завершён.
        let waiter = Task { await withCheckedContinuation { attempt.wait($0) } }
        // Обработчик отпускается, только когда ожидание сохранено; выдачи к этому моменту не было.
        #expect(await Self.waiterArrives(attempt))
        #expect(events.all.isEmpty)
        proceed.signal()

        #expect(await waiter.value == Self.timedOut)
        #expect(events.all == ["finished", "delivered"])
        // Кто приходит после окончания, получает итог сразу.
        #expect(await withCheckedContinuation { attempt.wait($0) } == Self.timedOut)
        #expect(events.all == ["finished", "delivered", "delivered"])
    }

    @Test func outcomeIsNotDeliveredTwiceAndNotBeforeTheAttemptIsFinished() async {
        // Ожидающий пришёл после выбранного итога, но до конца обработчика быть не может:
        // здесь обработчик уже завершён — выдача одна и после окончания.
        let events = Events()
        let attempt = events.attempt()
        attempt.finish(Self.cancelled)
        #expect(events.all == ["finished"])

        #expect(await withCheckedContinuation { attempt.wait($0) } == Self.cancelled)
        attempt.finish(.success)
        #expect(events.all == ["finished", "delivered"])
    }

    @Test func startAndFinishFromTwoThreadsNeverLeaveAStartedConnectionOpen() async {
        // Перебор идёт в отдельном потоке: потоки общего исполнителя тестов он не занимает.
        let mismatch = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            Thread {
                for _ in 0..<300 {
                    let closed = Mutex(0)
                    let reported = Mutex(0)
                    let started = Mutex(false)
                    let attempt = Self.attempt(onFinish: { wasStarted in
                        reported.withLock { $0 += 1 }
                        if wasStarted { closed.withLock { $0 += 1 } }
                    })
                    DispatchQueue.concurrentPerform(iterations: 2) { index in
                        if index == 0 {
                            attempt.begin(permit: .unrestricted) { started.withLock { $0 = true } }
                        } else {
                            attempt.finish(Self.cancelled)
                        }
                    }
                    // Либо соединение не начато, либо начато и закрыто.
                    let wasStarted = started.withLock { $0 }
                    let closures = closed.withLock { $0 }
                    if closures != (wasStarted ? 1 : 0) || reported.withLock({ $0 }) != 1 {
                        return continuation.resume(returning: "started \(wasStarted), closed \(closures), reported \(reported.withLock { $0 })")
                    }
                }
                continuation.resume(returning: nil)
            }.start()
        }
        #expect(mismatch == nil)
    }
}
