import Foundation
import Synchronization

/// Связь супервизора с планировщиком проверок соединения (R-12; FR-027,
/// FR-028, FR-069). Супервизор публикует состояние из своего исполнителя,
/// планировщик живёт в своём, задачи запросов — в третьем; состояние доходит
/// до планировщика с задержкой. Здесь хранится то, что должны видеть все трое,
/// и здесь же принимаются решения, которые не могут опираться на устаревшее
/// состояние:
///
/// - запись состояния супервизора: если процесс вышел из `Running` либо
///   сменился экземпляр, допуск выполняющейся проверки отзывается сразу, для
///   всех её запросов разом;
/// - начало соединения запросом: только при действующем допуске, а для
///   стартовой проверки — ещё и до конца стартового окна;
/// - присоединение Check Now к выполняющейся проверке — на тех же условиях;
///   ручная команда — и новая ручная проверка, и присоединение — принимается
///   только в стабильном `Running`: не во время подготовки перезапуска
///   (FR-011). Автоматические проверки подготовка не ограничивает;
/// - фиксация результата проверки: только при действующем допуске, который
///   при этом гасится; результат стартовой проверки, к которой не
///   присоединилась ручная, — только до конца стартового окна.
///
/// Все решения — под одной короткой блокировкой. Под ней нет ни ожиданий, ни
/// вызовов кода приложения: только чтение часов и сам старт соединения
/// (`CheckPermit.admit`). Отмена задач, публикации и запись в лог выполняются
/// планировщиком вне блокировки. Поэтому запись состояния не задерживает
/// супервизор, а вызов из обработчика публикации либо отмены безопасен.
///
/// Запись делается синхронно в обработчике супервизора, то есть раньше его
/// следующего действия: состояние `Stopping` записано до отправки сигнала.
public final class CheckGate: Sendable {
    private struct State {
        /// Последнее опубликованное и ещё не применённое планировщиком состояние супервизора.
        var pending: SupervisorStatus?
        /// С прошлого применения процесс выходил из `Running` либо сменился экземпляр.
        var wasInterrupted = false
        /// Маркер запуска работающего экземпляра по последнему состоянию; пусто — процесс не в `Running`.
        var running: String?
        /// Когда записан вход этого экземпляра в `Running`: от него считается стартовое окно (FR-027).
        var runningSince: MonotonicInstant?
        /// Период работы: заменяется при каждом входе в `Running` и выходе из него.
        var period = RunningPeriod()
        /// Проверка, допущенная к запросам и к результату; пусто — такой нет.
        var permit: CheckGeneration?
        /// Конец стартового окна для допущенной стартовой проверки, к которой
        /// не присоединилась ручная: позже соединение не начинается.
        var startNotAfter: MonotonicInstant?
        /// Задача, которая применит состояние в планировщике, создана и ещё не начата.
        var isWakePending = false
        /// По последнему состоянию идёт подготовка перезапуска работающего
        /// процесса: ручная команда не принимается (FR-011).
        var isPreparingRestart = false
    }

    private let state = Mutex(State())
    /// Часы планировщика: по ним записан вход в `Running` и сверяется граница окна.
    private let clock: any AppClock

    public init(clock: any AppClock) {
        self.clock = clock
    }

    /// Период работы по последнему записанному состоянию.
    package var period: RunningPeriod { state.withLock { $0.period } }

    /// Не применённое состояние супервизора.
    package struct Change: Sendable, Equatable {
        package var status: SupervisorStatus
        /// С прошлого применения процесс выходил из `Running` либо сменился экземпляр.
        package var wasInterrupted: Bool
        /// Когда записан вход работающего экземпляра в `Running`.
        package var runningSince: MonotonicInstant?
        package var period: RunningPeriod
    }

    /// Состояние супервизора опубликовано. Если процесс вышел из `Running`
    /// либо сменился экземпляр, допуск выполняющейся проверки отозван здесь же,
    /// до возврата: ни один её запрос больше не начнёт соединение, результата у
    /// неё не будет. Сами запросы отменяет планировщик, когда применит
    /// состояние. Возвращает период работы, к которому относится состояние.
    @discardableResult
    package func record(_ status: SupervisorStatus) -> RunningPeriod {
        state.withLock { state in
            let marker = status.process == .running ? status.managed?.identity.launchMarker : nil
            if marker != state.running {
                if state.running != nil { state.wasInterrupted = true }
                state.permit = nil
                state.startNotAfter = nil
                state.running = marker
                state.runningSince = marker == nil ? nil : clock.now()
                state.period = RunningPeriod()
            }
            state.isPreparingRestart = status.process == .running && status.isPreparingRestart
            state.pending = status
            return state.period
        }
    }

    /// Нужна ли задача, которая применит записанное состояние в планировщике.
    /// Пока созданная задача не начата, вторая не нужна: записанное применит она.
    package func claimWake() -> Bool {
        state.withLock { state in
            guard !state.isWakePending else { return false }
            state.isWakePending = true
            return true
        }
    }

    /// Задача применения состояния начата.
    package func wakeBegan() {
        state.withLock { $0.isWakePending = false }
    }

    /// Забирает ещё не применённое состояние.
    package func take() -> Change? {
        state.withLock { state in
            defer {
                state.pending = nil
                state.wasInterrupted = false
            }
            return state.pending.map {
                Change(status: $0, wasInterrupted: state.wasInterrupted, runningSince: state.runningSince, period: state.period)
            }
        }
    }

    /// Допускает проверку `run` экземпляра `instance`, если по последнему
    /// состоянию супервизора он работает и планировщик применил все его выходы
    /// из `Running`. `startNotAfter` — конец стартового окна для стартовой
    /// проверки: на нём и позже она не допускается; `isManual` — проверка по
    /// ручной команде: она допускается только в стабильном `Running`.
    /// Часы читаются под блокировкой один раз; этот момент — начало проверки:
    /// от него считаются её срок и период (FR-026, R-12). Возвращает допуск
    /// для её запросов и момент начала либо `nil`.
    package func launch(
        _ run: CheckGeneration, for instance: String?, startNotAfter: MonotonicInstant?, isManual: Bool = false
    ) -> (permit: CheckPermit, startedAt: MonotonicInstant)? {
        let startedAt = state.withLock { state -> MonotonicInstant? in
            guard state.running == instance, !state.wasInterrupted else { return nil }
            guard !isManual || !state.isPreparingRestart else { return nil }
            let now = clock.now()
            if let startNotAfter, now >= startNotAfter { return nil }
            state.permit = run
            state.startNotAfter = startNotAfter
            return now
        }
        return startedAt.map { (CheckPermit { [self] start in admit(run, start) }, $0) }
    }

    /// Действует ли допуск проверки `run` в момент `now`: он не отозван и не
    /// погашен, а граница стартового окна, если она есть, не пройдена. Время
    /// читается под блокировкой — в самой точке решения.
    private static func isOpen(_ run: CheckGeneration, _ state: State, at now: MonotonicInstant) -> Bool {
        guard state.permit == run else { return false }
        return state.startNotAfter.map { now < $0 } ?? true
    }

    /// Начинает соединение запроса проверки `run`, если её допуск действует.
    /// Решение и старт — под одной блокировкой с отзывом допуска: соединение
    /// начато либо целиком до отзыва, либо не начато вовсе. Часы читаются один
    /// раз; это же чтение получает `start` — по нему проба сверяет срок
    /// проверки: граница окна и срок оценены одним моментом. `start` — только
    /// сверка срока и `NWConnection.start`: он ставит соединение в очередь и
    /// возвращается, не ждёт сети и не вызывает обработчики.
    private func admit(_ run: CheckGeneration, _ start: (MonotonicInstant?) -> Void) -> Bool {
        state.withLock { state in
            let now = clock.now()
            guard Self.isOpen(run, state, at: now) else { return false }
            start(now)
            return true
        }
    }

    /// Присоединяет ручную команду к проверке `run`, если её допуск действует и
    /// процесс в стабильном `Running`: граница стартового окна с неё снимается,
    /// и она идёт до своего срока (FR-068). Проверка, пережившая окно, не
    /// присоединяет; во время подготовки перезапуска команда не принимается (FR-011).
    package func join(_ run: CheckGeneration) -> Bool {
        state.withLock { state in
            guard !state.isPreparingRestart, Self.isOpen(run, state, at: clock.now()) else { return false }
            state.startNotAfter = nil
            return true
        }
    }

    /// Фиксирует результат проверки `run`, если её допуск действует, и гасит
    /// допуск: только тогда у проверки есть результат — запись в лог и
    /// публикация (FR-052, FR-069). Стартовая проверка, к которой не
    /// присоединилась ручная, за границей окна результата не имеет: её
    /// отменяет конец окна (FR-027). Возвращает момент фиксации — время, по
    /// которому принято решение, — либо `nil`.
    package func commit(_ run: CheckGeneration) -> MonotonicInstant? {
        state.withLock { state in
            let now = clock.now()
            guard Self.isOpen(run, state, at: now) else { return nil }
            state.permit = nil
            state.startNotAfter = nil
            return now
        }
    }

    /// Гасит допуск проверки `run` без результата: она отменена планировщиком.
    package func close(_ run: CheckGeneration) {
        state.withLock { state in
            guard state.permit == run else { return }
            state.permit = nil
            state.startNotAfter = nil
        }
    }
}

extension CheckGate: StoredStateReporting {
    /// Не применённое состояние супервизора, признак выхода из `Running`,
    /// маркер работающего экземпляра, момент его входа в `Running`, период
    /// работы, допуск одной проверки, граница окна для неё, признак созданной
    /// задачи применения и признак подготовки перезапуска (R-19): по одному значению.
    public var storedState: [(name: String, value: Any)] {
        state.withLock {
            [
                ("pending", $0.pending as Any), ("wasInterrupted", $0.wasInterrupted), ("running", $0.running as Any),
                ("runningSince", $0.runningSince as Any), ("period", $0.period), ("permit", $0.permit as Any),
                ("startNotAfter", $0.startNotAfter as Any), ("isWakePending", $0.isWakePending),
                ("isPreparingRestart", $0.isPreparingRestart),
            ]
        }
    }
}
