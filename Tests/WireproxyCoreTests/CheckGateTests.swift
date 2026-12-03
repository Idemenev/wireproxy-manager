import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore

/// Связь супервизора с планировщиком проверок (R-12; FR-027, FR-028, FR-069):
/// допуск проверки к соединению, присоединение ручной команды и фиксация
/// результата исключают друг друга с записью состояния супервизора. Порядок
/// событий в тестах задан явно, время — подставное.
@Suite struct CheckGateTests {
    typealias Harness = SchedulerHarness
    static let other = "6F1B2C3D-0000-4000-8000-00000000B002"

    /// Начинает ли запрос проверки соединение по этому допуску.
    static func starts(_ permit: CheckPermit?) -> Bool {
        var started = false
        let isAdmitted = permit?.admit { _ in started = true } ?? false
        return isAdmitted && started
    }

    /// Допуск новой проверки работающего экземпляра.
    static func launch(_ gate: CheckGate, _ run: CheckGeneration = CheckGeneration(), for instance: String? = Harness.marker) -> CheckPermit? {
        gate.launch(run, for: instance, startNotAfter: nil)?.permit
    }

    @Test func checkIsAdmittedOnlyForTheInstanceThatIsRunning() {
        let gate = CheckGate(clock: FakeClock())
        // Без состояния супервизора экземпляра нет: планировщик, которому процесс задан напрямую, не ограничен.
        #expect(Self.starts(Self.launch(gate, for: nil)))
        #expect(Self.launch(gate) == nil)

        gate.record(Harness.status(.running))
        #expect(Self.starts(Self.launch(gate)))
        #expect(Self.launch(gate, for: Self.other) == nil)
        #expect(Self.launch(gate, for: nil) == nil)
    }

    @Test(arguments: [ProcessState.stopping, .stopped, .starting, .failed(.signal(9))])
    func leavingRunningRevokesThePermitOfEveryRequestBeforeTheRecordReturns(state: ProcessState) throws {
        let gate = CheckGate(clock: FakeClock())
        gate.record(Harness.status(.running))
        let run = CheckGeneration()
        // Один допуск на всю проверку: его получают запросы ко всем прокси.
        let permit = try #require(Self.launch(gate, run))
        #expect(Self.starts(permit))

        gate.record(Harness.status(state))

        // Ни один запрос не начнёт соединение; ручная команда не присоединится; результата нет.
        #expect(!Self.starts(permit) && !Self.starts(permit))
        #expect(!gate.join(run))
        #expect(gate.commit(run) == nil)
        #expect(Self.launch(gate) == nil)
    }

    @Test func changeOfTheInstanceRevokesThePermitOfThePreviousOne() throws {
        let gate = CheckGate(clock: FakeClock())
        gate.record(Harness.status(.running))
        let run = CheckGeneration()
        let permit = try #require(Self.launch(gate, run))

        gate.record(Harness.status(.running, marker: Self.other))

        #expect(!Self.starts(permit))
        #expect(gate.commit(run) == nil)
        #expect(Self.launch(gate) == nil)
    }

    @Test func returnOfTheSameInstanceIsNotCurrentUntilTheInterruptionIsApplied() throws {
        let gate = CheckGate(clock: FakeClock())
        gate.record(Harness.status(.running))
        _ = gate.take()
        let run = CheckGeneration()
        let permit = try #require(Self.launch(gate, run))
        // Остановка не удалась сразу: Stopping и снова Running того же экземпляра.
        gate.record(Harness.status(.stopping))
        gate.record(Harness.status(.running, notice: .stopFailed))

        // Прежняя проверка недействительна; новая не допускается, пока планировщик не применил переход.
        #expect(!Self.starts(permit))
        #expect(Self.launch(gate) == nil)
        let change = gate.take()
        #expect(change?.status.process == .running)
        #expect(change?.wasInterrupted == true)
        // Переход применён: новая проверка того же экземпляра допустима, прежняя — по-прежнему нет.
        #expect(Self.starts(Self.launch(gate)))
        #expect(!Self.starts(permit) && gate.commit(run) == nil)
        #expect(gate.take() == nil)
    }

    @Test func changeWithoutLeavingRunningIsNotAnInterruption() throws {
        let gate = CheckGate(clock: FakeClock())
        let period = gate.record(Harness.status(.running))
        #expect(gate.take()?.wasInterrupted == false)
        let run = CheckGeneration()
        let permit = try #require(Self.launch(gate, run))
        // Подготовка перезапуска и сообщение об ошибке: процесс тот же и работает.
        #expect(gate.record(Harness.status(.running, preparingRestart: true)) == period)
        #expect(gate.record(Harness.status(.running, notice: .stopFailed)) == period)

        #expect(gate.take()?.wasInterrupted == false)
        #expect(Self.starts(permit))
        #expect(gate.commit(run) != nil)
    }

    // MARK: - Период работы и момент входа в Running

    @Test func periodIsReplacedOnEveryEntryIntoRunningAndEveryExitFromIt() {
        let gate = CheckGate(clock: FakeClock())
        let stopped = gate.record(Harness.status(.stopped))
        #expect(gate.record(Harness.status(.starting)) == stopped)
        let running = gate.record(Harness.status(.running))
        let stopping = gate.record(Harness.status(.stopping))
        let returned = gate.record(Harness.status(.running, notice: .stopFailed))
        let another = gate.record(Harness.status(.running, marker: Self.other))

        #expect(running != stopped && stopping != running && returned != stopping && returned != running && another != returned)
        // Планировщик получает период вместе с состоянием.
        #expect(gate.take()?.period == another)
    }

    @Test func entryIntoRunningIsTimedWhenItIsRecordedNotWhenItIsApplied() {
        let clock = FakeClock()
        let gate = CheckGate(clock: clock)
        clock.move(by: .seconds(3))
        let recordedAt = clock.now()
        gate.record(Harness.status(.running))
        clock.move(by: .seconds(4))
        // Состояние того же периода момент входа не меняет.
        gate.record(Harness.status(.running, notice: .stopFailed))

        #expect(gate.take()?.runningSince == recordedAt)

        gate.record(Harness.status(.stopping))
        #expect(gate.take()?.runningSince == nil)
        clock.move(by: .seconds(1))
        gate.record(Harness.status(.running, marker: Self.other))
        #expect(gate.take()?.runningSince == recordedAt.advanced(by: .seconds(5)))
    }

    // MARK: - Граница стартового окна

    @Test(arguments: [Duration.zero, .milliseconds(1)])
    func startupCheckStartsNoConnectionAndIsNotJoinedAtTheEndOfTheWindowOrLater(late: Duration) throws {
        let clock = FakeClock()
        let gate = CheckGate(clock: clock)
        gate.record(Harness.status(.running))
        let run = CheckGeneration()
        let end = clock.now().advanced(by: .seconds(10))
        let permit = try #require(gate.launch(run, for: Harness.marker, startNotAfter: end)?.permit)
        clock.move(by: .seconds(10) - .nanoseconds(1))
        #expect(Self.starts(permit))

        clock.move(by: .nanoseconds(1) + late)

        // Время сверяется в самой точке допуска: за границей окна запрос не уходит.
        #expect(!Self.starts(permit))
        // Поздняя ручная команда к пережившей окно проверке не присоединяется.
        #expect(!gate.join(run))
        // И результата у неё нет: её отменяет конец окна.
        #expect(gate.commit(run) == nil)
    }

    @Test func resultOfAStartupCheckIsCommittedBeforeTheEndOfTheWindowAtTheMomentOfTheDecision() throws {
        let clock = FakeClock()
        let gate = CheckGate(clock: clock)
        gate.record(Harness.status(.running))
        let run = CheckGeneration()
        _ = try #require(gate.launch(run, for: Harness.marker, startNotAfter: clock.now().advanced(by: .seconds(10))))
        clock.move(by: .seconds(10) - .nanoseconds(1))

        // Момент фиксации — время, по которому принято решение.
        #expect(gate.commit(run) == clock.now())
        #expect(gate.commit(run) == nil)
    }

    @Test func checkJoinedByTheManualCommandIsNoLongerBoundByTheWindow() throws {
        let clock = FakeClock()
        let gate = CheckGate(clock: clock)
        gate.record(Harness.status(.running))
        let run = CheckGeneration()
        let permit = try #require(gate.launch(run, for: Harness.marker, startNotAfter: clock.now().advanced(by: .seconds(10)))?.permit)
        clock.move(by: .seconds(9))

        #expect(gate.join(run))
        clock.move(by: .seconds(3))

        // Присоединённая проверка идёт до своего срока (FR-068).
        #expect(Self.starts(permit))
        #expect(gate.join(run))
        #expect(gate.commit(run) != nil)
    }

    @Test func startGetsTheSameReadingOfTheClockThatAdmittedIt() throws {
        let clock = FakeClock()
        let gate = CheckGate(clock: clock)
        gate.record(Harness.status(.running))
        let permit = try #require(gate.launch(CheckGeneration(), for: Harness.marker, startNotAfter: clock.now().advanced(by: .seconds(10)))?.permit)
        clock.move(by: .seconds(3))
        var admittedAt: MonotonicInstant?

        #expect(permit.admit { admittedAt = $0 })

        // По этому чтению проба сверяет срок проверки: граница окна и срок оценены одним моментом.
        #expect(admittedAt == clock.now())
    }

    @Test(arguments: [Duration.zero, .milliseconds(1)])
    func startupCheckIsNotAdmittedAtTheEndOfTheWindowOrLater(late: Duration) {
        let clock = FakeClock()
        let gate = CheckGate(clock: clock)
        gate.record(Harness.status(.running))
        let end = clock.now().advanced(by: .seconds(10))
        clock.move(by: .seconds(10) + late)

        // Допуска нет: проверка не начата и результата у неё не будет.
        let run = CheckGeneration()
        #expect(gate.launch(run, for: Harness.marker, startNotAfter: end) == nil)
        #expect(gate.commit(run) == nil)
        // Проверка без границы окна допускается в тот же момент.
        #expect(gate.launch(CheckGeneration(), for: Harness.marker, startNotAfter: nil)?.startedAt == clock.now())
    }

    @Test func startOfACheckIsTheMomentItIsAdmitted() {
        let clock = FakeClock()
        let gate = CheckGate(clock: clock)
        gate.record(Harness.status(.running))
        clock.move(by: .milliseconds(9999))

        // Начало — тот же момент, по которому сверена граница окна.
        #expect(gate.launch(CheckGeneration(), for: Harness.marker, startNotAfter: clock.now().advanced(by: .milliseconds(1)))?.startedAt == clock.now())
    }

    // MARK: - Ручная команда во время подготовки перезапуска (FR-011)

    @Test func manualCommandIsNotAcceptedWhileARestartIsBeingPreparedButAutomaticChecksAre() throws {
        let gate = CheckGate(clock: FakeClock())
        gate.record(Harness.status(.running))
        let automatic = CheckGeneration()
        let permit = try #require(Self.launch(gate, automatic))

        // Подготовка перезапуска: тот же процесс работает, период не меняется.
        gate.record(Harness.status(.running, preparingRestart: true))

        // Ни новая ручная проверка, ни присоединение к идущей не принимаются…
        #expect(gate.launch(CheckGeneration(), for: Harness.marker, startNotAfter: nil, isManual: true) == nil)
        #expect(!gate.join(automatic))
        // …а идущая автоматическая проверка продолжается и фиксирует результат.
        #expect(Self.starts(permit))
        #expect(gate.commit(automatic) != nil)
        #expect(Self.starts(Self.launch(gate)))

        // Подготовка кончилась, процесс тот же: ручная команда снова принимается.
        gate.record(Harness.status(.running, notice: .stopFailed))
        let manual = CheckGeneration()
        #expect(gate.launch(manual, for: Harness.marker, startNotAfter: nil, isManual: true) != nil)
        #expect(gate.join(manual))
    }

    // MARK: - Фиксация результата

    @Test func resultIsCommittedOnceAndOnlyWhileThePermitIsValid() throws {
        let gate = CheckGate(clock: FakeClock())
        gate.record(Harness.status(.running))
        let run = CheckGeneration()
        let permit = try #require(Self.launch(gate, run))

        #expect(gate.commit(run) != nil)

        // Допуск погашен: второго результата нет, запросы оконченной проверки соединений не начинают.
        #expect(gate.commit(run) == nil)
        #expect(!Self.starts(permit))
        #expect(!gate.join(run))
        // Процесс работает: следующая проверка допустима.
        #expect(Self.starts(Self.launch(gate)))
    }

    // MARK: - Взаимное исключение

    @Test func recordWaitsForAStartInProgressAndThenRevokesThePermit() throws {
        let gate = CheckGate(clock: FakeClock())
        gate.record(Harness.status(.running))
        let run = CheckGeneration()
        let permit = try #require(Self.launch(gate, run))
        let entering = DispatchSemaphore(value: 0)
        let returned = DispatchSemaphore(value: 0)
        let recording = Thread {
            entering.signal()
            gate.record(Harness.status(.stopping))
            returned.signal()
        }
        var returnedDuringTheStart = true

        let isStarted = permit.admit { _ in
            // Старт соединения идёт. Второй поток подтверждает, что входит в запись состояния…
            recording.start()
            entering.wait()
            // …и не выходит из неё, пока старт не окончен: ожидание с пределом
            // подтверждает отсутствие события, порядок задан сигналом выше.
            returnedDuringTheStart = returned.wait(timeout: .now() + .milliseconds(200)) == .success
        }
        if !returnedDuringTheStart { returned.wait() }

        // Соединение начато целиком до отзыва: его закроет отмена запроса. После записи допуска нет.
        #expect(isStarted && !returnedDuringTheStart)
        #expect(!Self.starts(permit))
        #expect(gate.commit(run) == nil)
    }

    // MARK: - Задача применения состояния

    @Test func onlyOneTaskThatAppliesTheStatusIsPendingAtATime() {
        let gate = CheckGate(clock: FakeClock())
        gate.record(Harness.status(.running))
        #expect(gate.claimWake())
        // Состояния, записанные до начала созданной задачи, применит она же: второй не нужно.
        gate.record(Harness.status(.stopping))
        #expect(!gate.claimWake())
        #expect(!gate.claimWake())

        gate.wakeBegan()
        // Задача начата: для состояния, записанного позже, нужна новая.
        #expect(gate.claimWake())
        #expect(!gate.claimWake())
    }
}
