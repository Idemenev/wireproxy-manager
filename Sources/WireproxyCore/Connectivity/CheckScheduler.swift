import Foundation

/// Состояние расписания проверок (data-model.md `CheckSchedule`).
public struct CheckSchedule: Sendable, Equatable {
    /// Текущая метка поколения.
    public var generation = CheckGeneration()
    /// Конец стартового окна; пусто вне окна.
    public var startupWindowEnd: MonotonicInstant?
    /// Опубликован ли в стартовом окне хотя бы один результат.
    public var publishedInWindow = false
    /// Последний полученный, но ещё не опубликованный результат стартовой проверки.
    public var lastResult: [ConnectivityState]?
    /// Время следующей проверки: повтор, периодическая или после пробуждения.
    public var nextStart: MonotonicInstant?
}

/// Точки исполнения планировщика, о которых узнаёт тест (R-12): по ним тест
/// задаёт порядок событий в гонках и узнаёт, что событие обработано, не
/// полагаясь на паузы. Приложение их не наблюдает.
package enum CheckPoint: Sendable, Equatable {
    /// Новая проверка: перед запросом допуска.
    case launching
    /// Check Now: перед присоединением к выполняющейся проверке.
    case joining
    /// Проверка окончена: перед фиксацией её результата.
    case committing
    /// Обработчик таймера либо ответа пробы отработал.
    case handled
}

/// Планировщик проверок соединения (R-12): единственное место, где решается,
/// когда проверять и что публиковать. Время получает только через порт часов.
///
/// Каждый вход планировщика — команда, таймер, ответ пробы — начинается
/// одинаково: сначала применяется опубликованное состояние супервизора, затем
/// конец стартового окна, если его время прошло, и только потом обрабатывается
/// само событие. Поэтому результат на границе не зависит от того, в каком
/// порядке обработчики получили исполнение.
///
/// Одна проверка за раз — один запуск по всем проверяемым прокси. Результат
/// проверки публикуется по её окончании: когда ответили все прокси либо истёк
/// срок. Проверка успешна, если успешны все её прокси. Прокси в состоянии
/// `Check unavailable` в расписании не участвует (FR-073).
public actor CheckScheduler {
    /// Стартовое окно: от подтверждения запуска процесса (FR-027).
    public static let startupWindow: Duration = .seconds(10)
    /// Период: от начала предыдущей проверки любого вида.
    public static let period: Duration = .seconds(60)
    /// Через сколько после выхода из сна начинается проверка (FR-029).
    public static let wakeDelay: Duration = .seconds(5)
    /// Задержки стартовых повторов после неуспешной проверки; последняя повторяется.
    public static let retryDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]

    /// Прокси работающего экземпляра и состояния их соединения; пусто, пока процесс не работает.
    public private(set) var proxies: [ProxyConnectivity] = []
    public private(set) var schedule = CheckSchedule()
    /// Выполняющаяся проверка.
    public private(set) var run: CheckRun?

    private let probe: any ConnectivityProbe
    private let clock: any AppClock
    private let logStore: any LogStore
    private let onChange: @Sendable (ConnectivitySnapshot) -> Void
    private let observe: @Sendable (CheckPoint) -> Void
    /// Состояния супервизора на пути к планировщику и допуск выполняющейся проверки.
    private let gate: CheckGate
    private var checkURL: URL
    /// Параметры прокси работающего экземпляра, включая учётные данные (FR-067).
    private var endpoints: [ProxyEndpoint] = []
    /// Ответы прокси в выполняющейся проверке, по одному на прокси экземпляра.
    private var outcomes: [ProbeOutcome?] = []
    /// Запросы выполняющейся проверки: по одному на проверяемый прокси.
    private var requests: [Task<Void, Never>] = []
    private var deadlineTimer: (any ClockTimer)?
    /// Таймер следующей проверки и её вид.
    private var nextTimer: (any ClockTimer)?
    private var nextTrigger = CheckTrigger.periodic
    private var windowTimer: (any ClockTimer)?
    /// Какая по счёту задержка стартового повтора следующая; не больше числа задержек.
    private var retryStep = 0
    /// Маркер запуска экземпляра, прокси которого проверяются; пусто, пока процесс не работает.
    private var instance: String?
    /// Период работы по последнему применённому состоянию супервизора: им помечены публикации.
    private var period: RunningPeriod
    /// Маркер экземпляра, проверки которого прекращены последними: если он же
    /// вернётся в `Running`, запуска не было и стартовое окно не открывается.
    private var stoppedInstance: String?
    /// Начало последней начатой проверки: от него считается период (R-12).
    private var lastStart: MonotonicInstant?

    public init(
        probe: any ConnectivityProbe, clock: any AppClock, logStore: any LogStore, checkURL: URL,
        onChange: @escaping @Sendable (ConnectivitySnapshot) -> Void = { _ in }
    ) {
        self.init(probe: probe, clock: clock, logStore: logStore, checkURL: checkURL, onChange: onChange, observing: { _ in })
    }

    /// Планировщик с наблюдением за точками исполнения — для тестов гонок.
    package init(
        probe: any ConnectivityProbe, clock: any AppClock, logStore: any LogStore, checkURL: URL,
        onChange: @escaping @Sendable (ConnectivitySnapshot) -> Void = { _ in }, observing observe: @escaping @Sendable (CheckPoint) -> Void
    ) {
        self.probe = probe
        self.clock = clock
        self.logStore = logStore
        self.checkURL = checkURL
        self.onChange = onChange
        self.observe = observe
        let gate = CheckGate(clock: clock)
        self.gate = gate
        period = gate.period
    }

    // MARK: - События

    /// Запуск процесса подтверждён сейчас: окно открыто, первая проверка начата сразу.
    public func processStarted(_ endpoints: [ProxyEndpoint]) {
        processStarted(endpoints, confirmedAt: clock.now())
    }

    /// Запуск процесса подтверждён в момент `confirmedAt`: стартовое окно
    /// считается от него, а не от момента, когда планировщик о нём узнал
    /// (FR-027). Если окно к этому моменту уже прошло, его нет: проверка
    /// начинается сразу как обычная — результат показан при любом исходе,
    /// стартовых повторов нет.
    private func processStarted(_ endpoints: [ProxyEndpoint], confirmedAt: MonotonicInstant) {
        adopt(endpoints)
        guard hasCheckable else { return }
        let end = confirmedAt.advanced(by: Self.startupWindow)
        if clock.now() < end {
            schedule.startupWindowEnd = end
            windowTimer = clock.schedule(at: end) { [weak self] in Task { await self?.windowTimerFired() } }
        }
        start(.startup)
    }

    /// Процесс взят под управление после сбоя приложения: проверка сразу, окна нет.
    public func processAdopted(_ endpoints: [ProxyEndpoint]) {
        adopt(endpoints)
        start(.adoption)
    }

    /// Остановка, перезапуск, завершение процесса: новая метка, таймеры сняты,
    /// состояния соединения нет.
    public func processStopped() {
        guard !endpoints.isEmpty || !proxies.isEmpty else { return }
        reset()
        instance = nil
        endpoints = []
        proxies = []
        onChange(connectivity)
    }

    /// Check Now: присоединяется к выполняющейся проверке либо начинает новую.
    /// Доступна, только если есть проверяемый прокси и процесс в стабильном
    /// `Running` — не во время подготовки перезапуска (FR-011, FR-068). Команда
    /// принята, только если проверка действительно допущена: присоединение и
    /// запуск решаются связью с супервизором, а не по состоянию планировщика.
    public func checkNow() -> CommandResult {
        // Присоединение может не удаться, если в этом же входе процесс вышел из
        // `Running` либо кончилось стартовое окно: тогда состояние применяется
        // ещё раз, и команда решается заново — один раз.
        for _ in 0..<2 {
            enter()
            guard hasCheckable else { return .rejected }
            guard let current = run else { return start(.manual) ? .accepted : .rejected }
            observe(.joining)
            if gate.join(current.marker) {
                run?.manualJoined = true
                return .accepted
            }
        }
        return .rejected
    }

    /// Выход из сна. При работающем процессе: новая метка, выполняющаяся
    /// проверка отменена, окно закрыто, проверка — через 5 секунд (FR-029).
    public func systemDidWake() {
        enter()
        guard !endpoints.isEmpty else { return }
        reset()
        guard hasCheckable else { return }
        markChecking()
        scheduleNext(at: clock.now().advanced(by: Self.wakeDelay), .wake)
    }

    /// Смена адреса проверки. При работающем процессе: новая метка, проверка
    /// по новому адресу сразу (FR-043).
    public func checkURLChanged(_ url: URL) {
        enter()
        guard url != checkURL else { return }
        checkURL = url
        guard !endpoints.isEmpty else { return }
        let window = schedule.startupWindowEnd
        let published = schedule.publishedInWindow
        reset()
        guard hasCheckable else { return }
        // Стартовое окно, если оно шло, продолжается.
        if let window {
            schedule.startupWindowEnd = window
            schedule.publishedInWindow = published
            windowTimer = clock.schedule(at: window) { [weak self] in Task { await self?.windowTimerFired() } }
        }
        markChecking()
        start(.addressChange)
    }

    /// Состояние супервизора изменилось: планировщик узнаёт о запуске,
    /// остановке и взятии процесса под управление. Проверки идут только при
    /// состоянии `Running` (FR-028).
    public func supervisorChanged(_ status: SupervisorStatus) {
        gate.record(status)
        applySupervisorStatus()
    }

    /// Состояние супервизора опубликовано. Вызывается синхронно из обработчика
    /// супервизора, из его исполнителя: запись и отзыв допуска идущей проверки —
    /// в самом вызове, раньше следующего действия супервизора. Остальное, в том
    /// числе отмену уже начатых запросов, планировщик делает в своём
    /// исполнителе: сетевые проверки не задерживают остановку процесса.
    /// Возвращает период работы, к которому относится состояние: с ним
    /// интерфейс сверяет публикации планировщика.
    @discardableResult
    nonisolated public func supervisorStatusPublished(_ status: SupervisorStatus) -> RunningPeriod {
        let period = gate.record(status)
        // Задача применения — не больше одной не начатой: состояния, записанные
        // до её начала, применит она же.
        if gate.claimWake() { Task { await self.wake() } }
        return period
    }

    private func wake() {
        gate.wakeBegan()
        applySupervisorStatus()
    }

    /// Только запись состояния супервизора, без применения: так тесты
    /// воспроизводят задержку планировщика.
    @discardableResult
    nonisolated package func recordSupervisorStatus(_ status: SupervisorStatus) -> RunningPeriod {
        gate.record(status)
    }

    /// Применяет опубликованное состояние супервизора. Вызывается и в начале
    /// каждого входа планировщика: таймер, ответ или команда не действуют по
    /// устаревшему состоянию.
    public func applySupervisorStatus() {
        guard let change = gate.take() else { return }
        period = change.period
        let managed = change.status.process == .running ? change.status.managed : nil
        let marker = managed?.identity.launchMarker
        // Запросы прежнего периода работы отменяются после того, как новое
        // состояние применено: отмена закрывает соединения и не должна его
        // задерживать. Соединений они больше не начнут: допуск отозван записью.
        var abandoned: [Task<Void, Never>] = []
        defer { for request in abandoned { request.cancel() } }
        if change.wasInterrupted || marker != instance {
            abandoned = requests
            requests = []
        }
        // Процесс выходил из `Running`: проверки прежнего периода работы
        // недействительны, даже если в `Running` вернулся тот же экземпляр (FR-069).
        if instance != nil, change.wasInterrupted || marker != instance {
            stoppedInstance = instance
            processStopped()
        }
        // Вернуться в `Running` прежний экземпляр может только из `Stopping`:
        // иначе процесса больше нет, и помнить его незачем.
        if change.status.process != .stopping, marker == nil { stoppedInstance = nil }
        guard marker != instance, let managed else { return }
        instance = marker
        let isReturning = marker == stoppedInstance
        stoppedInstance = nil
        // Вернувшийся экземпляр не запускался заново: проверка сразу, стартового окна нет.
        // Пояснение о его учётных данных уже записано: повторно — нет.
        if isReturning {
            adopt(managed.proxies, explaining: false)
            start(.adoption)
        } else if managed.origin == .adopted {
            processAdopted(managed.proxies)
        } else {
            processStarted(managed.proxies, confirmedAt: change.runningSince ?? clock.now())
        }
    }

    /// Начало каждого входа планировщика: состояние супервизора, затем конец
    /// стартового окна по времени.
    private func enter() {
        applySupervisorStatus()
        expireWindowIfDue()
    }

    /// Обход состояния для описи (R-19, SC-023) выполняется внутри актора.
    /// Приложение этот метод не вызывает.
    public func inspectState<Report: Sendable>(_ body: @Sendable (CheckScheduler) -> Report) -> Report {
        body(self)
    }

    // MARK: - Проверка

    /// Состояния соединения вместе с экземпляром, к которому они относятся.
    public var connectivity: ConnectivitySnapshot { ConnectivitySnapshot(instance: instance, period: period, proxies: proxies) }

    private var hasCheckable: Bool { proxies.contains { $0.state.isCheckable } }

    /// `explaining` — записать пояснение о невосстановленных учётных данных:
    /// не нужно, если в `Running` вернулся тот же экземпляр.
    private func adopt(_ endpoints: [ProxyEndpoint], explaining: Bool = true) {
        reset()
        self.endpoints = endpoints
        proxies = endpoints.map { ProxyConnectivity(initial: $0) }
        onChange(connectivity)
        // Пояснение о невосстановленных учётных данных — один раз на экземпляр (R-08, R-26).
        guard explaining else { return }
        let at = clock.wallTime()
        for endpoint in endpoints where endpoint.credentials == .notRecovered {
            let proxy = IPAddress(endpoint.host).map { ProxyReference(kind: endpoint.kind, endpoint: SocketEndpoint(address: $0, port: endpoint.port)) }
            logStore.appendMessage(.proxyCredentialsNotRecovered(proxy), createdAt: at)
        }
    }

    /// Новая метка поколения; выполняющаяся проверка отменена, таймеры сняты, окно закрыто.
    private func reset() {
        cancelRun()
        nextTimer?.cancel()
        nextTimer = nil
        windowTimer?.cancel()
        windowTimer = nil
        retryStep = 0
        lastStart = nil
        schedule = CheckSchedule()
    }

    private func cancelRun() {
        if let run { gate.close(run.marker) }
        for request in requests { request.cancel() }
        requests = []
        deadlineTimer?.cancel()
        deadlineTimer = nil
        outcomes = []
        run = nil
    }

    /// Состояние проверяемых прокси — `Checking…`: прежний результат устарел.
    private func markChecking() {
        var changed = proxies
        for index in changed.indices where changed[index].state.isCheckable { changed[index].state = .checking }
        publish(changed)
    }

    /// Публикует состояния с меткой периода работы. Вызывается вне блокировок.
    /// Результат проверки сюда попадает только после фиксации (`finish`);
    /// публикацию, запоздавшую к смене периода, отбрасывает интерфейс (FR-069).
    private func publish(_ states: [ProxyConnectivity]) {
        guard states != proxies else { return }
        proxies = states
        onChange(connectivity)
    }

    /// Начинает проверку всех проверяемых прокси. Срок задаётся один раз и
    /// передаётся каждому запросу: другого срока у пробы нет (FR-026).
    /// Возвращает, начата ли проверка.
    @discardableResult
    private func start(_ trigger: CheckTrigger) -> Bool {
        guard run == nil, hasCheckable else { return false }
        let marker = CheckGeneration()
        observe(.launching)
        // Допуск выдаёт связь с супервизором, и момент допуска — начало проверки:
        // по нему же сверены граница окна и состояние процесса. После начала
        // остановки проверка не начинается, а её запрос, уже получивший допуск,
        // не начнёт соединение (FR-028). Ручная проверка допускается только в
        // стабильном `Running` (FR-011). Стартовая проверка на конце окна и
        // позже не допускается (FR-027).
        let windowEnd = trigger == .startup ? schedule.startupWindowEnd : nil
        guard let admitted = gate.launch(marker, for: instance, startNotAfter: windowEnd, isManual: trigger == .manual) else {
            // Окно кончилось раньше допуска: проверка не начата, расписание не
            // меняется — конец окна применяется сейчас, следующая — плановая от
            // начала последней начатой. Если начатых в этом периоде работы ещё
            // нет, окна для процесса нет: проверка начинается как обычная.
            guard windowEnd != nil else { return false }
            expireWindowIfDue()
            guard schedule.startupWindowEnd == nil, lastStart == nil else { return false }
            return start(.startup)
        }
        let permit = admitted.permit
        let now = admitted.startedAt
        let started = CheckRun(generation: schedule.generation, trigger: trigger, startedAt: now, marker: marker)
        run = started
        outcomes = Array(repeating: nil, count: endpoints.count)
        for (index, endpoint) in endpoints.enumerated() where proxies[index].state.isCheckable {
            let request = CheckParameters.request(for: endpoint, checkURL: checkURL, deadline: started.deadline)
            requests.append(
                Task { [probe] in
                    let outcome = await probe.check(request, permit: permit)
                    self.answered(marker, index, outcome)
                })
        }
        deadlineTimer = clock.schedule(at: started.deadline) { [weak self] in Task { await self?.deadlineTimerFired(marker) } }
        lastStart = now
        // Следующая проверка — через период от начала этой.
        scheduleNext(at: now.advanced(by: Self.period), .periodic)
        return true
    }

    private func scheduleNext(at time: MonotonicInstant, _ trigger: CheckTrigger) {
        nextTimer?.cancel()
        schedule.nextStart = time
        nextTrigger = trigger
        let generation = schedule.generation
        nextTimer = clock.schedule(at: time) { [weak self] in Task { await self?.nextStartReached(generation, time) } }
    }

    private func nextStartReached(_ generation: CheckGeneration, _ time: MonotonicInstant) {
        defer { observe(.handled) }
        // Стартовый повтор, обработчик которого получил исполнение за границей
        // окна, здесь уже заменён плановой проверкой (FR-027).
        enter()
        guard generation == schedule.generation, schedule.nextStart == time else { return }
        nextTimer = nil
        schedule.nextStart = nil
        start(nextTrigger)
    }

    /// Плановая проверка — через период от начала последней начатой.
    private func restorePeriodicCheck() {
        guard let lastStart else { return }
        scheduleNext(at: lastStart.advanced(by: Self.period), .periodic)
    }

    /// Ответ одного прокси. Ответ прежней проверки отбрасывается (FR-069).
    private func answered(_ marker: CheckGeneration, _ index: Int, _ outcome: ProbeOutcome) {
        defer { observe(.handled) }
        enter()
        guard let current = run, current.marker == marker, outcomes.indices.contains(index), outcomes[index] == nil else { return }
        // Срок проверки один: ответ на сроке или позже — тайм-аут, в каком бы
        // порядке ни получили исполнение ответ и обработчик таймера (FR-026).
        guard clock.now() < current.deadline else { return timeOut(marker) }
        outcomes[index] = outcome
        let isComplete = proxies.indices.allSatisfy { !proxies[$0].state.isCheckable || outcomes[$0] != nil }
        if isComplete { finish() }
    }

    private func deadlineTimerFired(_ marker: CheckGeneration) {
        defer { observe(.handled) }
        enter()
        timeOut(marker)
    }

    /// Срок проверки истёк: не ответившие прокси — `Connection timed out`.
    private func timeOut(_ marker: CheckGeneration) {
        guard run?.marker == marker else { return }
        for index in outcomes.indices where proxies[index].state.isCheckable && outcomes[index] == nil {
            outcomes[index] = .failure(reason: .timedOut, systemErrorCode: nil)
        }
        finish()
    }

    /// Проверка окончена: результат записан в лог и опубликован либо запомнен.
    private func finish() {
        guard let finished = run else { return }
        let answers = outcomes
        observe(.committing)
        // Фиксация результата: допуск гасится, и только после этого идут запись
        // в лог и публикация. Результата нет, если допуск отозван — процесс
        // вышел из `Running` раньше, чем планировщик это применил (FR-069), —
        // либо если стартовое окно кончилось, пока обрабатывался последний
        // ответ неприсоединённой стартовой проверки (FR-027): тогда состояние
        // и конец окна применяются сейчас. Момент фиксации — время, по
        // которому решается всё дальнейшее в этом входе.
        guard let now = gate.commit(finished.marker) else { return enter() }
        cancelRun()
        let at = clock.wallTime()
        var result = proxies
        var isSuccessful = true
        // Записи о неудачах — после публикации и расписания: медленный диск их не задерживает.
        var failures: [DiagnosticMessage] = []
        defer { for message in failures { logStore.appendMessage(message, createdAt: at) } }
        for (index, answer) in answers.enumerated() {
            switch answer {
            case .success:
                result[index].state = .available(at: at)
            case .failure(let reason, let code):
                isSuccessful = false
                result[index].state = .unavailable(reason: reason, at: at)
                // Каждая неудачная проверка записывается в лог (FR-052).
                failures.append(failureMessage(endpoints[index], reason, code))
            case nil:
                break
            }
        }

        let windowEnd = schedule.startupWindowEnd
        let inWindow = windowEnd.map { now < $0 } ?? false
        // Неуспешный результат автоматической проверки в окне не публикуется,
        // пока в окне нет ни одной публикации (FR-027).
        if isSuccessful || !inWindow || schedule.publishedInWindow || finished.manualJoined {
            schedule.lastResult = nil
            if inWindow { schedule.publishedInWindow = true }
            publish(result)
        } else {
            schedule.lastResult = result.map(\.state)
        }
        // Стартовый повтор — только после неуспешной проверки и только в пределах окна.
        if !isSuccessful, let windowEnd, inWindow {
            let delay = Self.retryDelays[min(retryStep, Self.retryDelays.count - 1)]
            retryStep = min(retryStep + 1, Self.retryDelays.count - 1)
            let retry = now.advanced(by: delay)
            if retry < windowEnd { scheduleNext(at: retry, .startup) }
        }
    }

    private func windowTimerFired() {
        enter()
        observe(.handled)
    }

    /// Конец стартового окна — отдельное правило отмены, не связанное со сроком
    /// проверки. Применяется по времени в начале каждого входа планировщика, а
    /// не только обработчиком своего таймера: ответ, срок проверки и Check Now,
    /// получившие исполнение раньше него, видят окно уже закрытым.
    private func expireWindowIfDue() {
        guard let end = schedule.startupWindowEnd, clock.now() >= end else { return }
        windowTimer?.cancel()
        windowTimer = nil
        schedule.startupWindowEnd = nil
        schedule.publishedInWindow = false
        // Отменяется только стартовая проверка: проверка иного вида — по смене
        // адреса либо периодическая — идёт до своего срока.
        if let current = run, current.trigger == .startup {
            // Проверка, к которой присоединилась ручная, продолжается до своего
            // срока: её результат будет показан при любом исходе.
            if current.manualJoined {
                schedule.lastResult = nil
                return
            }
            // Период отсчитывается от начала отменённой проверки.
            cancelRun()
            restorePeriodicCheck()
        } else if run == nil, schedule.nextStart == nil || nextTrigger == .startup {
            // Назначенный стартовый повтор за границей окна не выполняется; если
            // обработчик повтора уже снял его и упёрся в границу окна, плановая
            // проверка назначается здесь же.
            restorePeriodicCheck()
        }
        // Публикуется последний полученный результат.
        if let last = schedule.lastResult {
            schedule.lastResult = nil
            var result = proxies
            for index in result.indices where index < last.count && result[index].state.isCheckable { result[index].state = last[index] }
            publish(result)
        }
    }

    /// Запись приложения о неудачной проверке: только поля из каталога (FR-037, R-26).
    private func failureMessage(_ endpoint: ProxyEndpoint, _ reason: CheckFailureReason, _ code: Int32?) -> DiagnosticMessage {
        guard let address = IPAddress(endpoint.host) else { return .connectivityCheckFailed(reason: reason, details: nil) }
        return .connectivityCheckFailed(
            reason: reason,
            details: ConnectivityFailureDetails(
                proxy: ProxyReference(kind: endpoint.kind, endpoint: SocketEndpoint(address: address, port: endpoint.port)),
                target: CheckTarget(checkURL: checkURL),
                // Код ошибки TLS — код системы безопасности, остальные — коды POSIX.
                error: code.map { SystemErrorInfo(category: reason == .tlsError ? .osStatus : .posix, code: $0) }))
    }
}
