import Foundation

/// Что супервизор сообщает интерфейсу (data-model.md `ProcessState`, `OperationNotice`).
public struct SupervisorStatus: Sendable, Equatable {
    public var process: ProcessState
    /// Ошибка операции: показывается отдельно от состояния процесса.
    public var notice: OperationNotice?
    /// Идёт подготовка перезапуска: надпись состояния остаётся `Running`, но
    /// команды Start, Stop и Restart недоступны (FR-011).
    public var isPreparingRestart: Bool
    /// Процесс под управлением с подтверждённой принадлежностью.
    public var managed: ManagedProcess?

    public init(process: ProcessState, notice: OperationNotice?, isPreparingRestart: Bool, managed: ManagedProcess?) {
        self.process = process
        self.notice = notice
        self.isPreparingRestart = isPreparingRestart
        self.managed = managed
    }
}

/// Принята ли команда. Отклонённая команда в очередь не ставится (FR-011).
public enum CommandResult: Sendable, Equatable {
    case accepted
    case rejected
}

/// Кто инициировал завершение приложения (R-21).
public enum QuitInitiator: Sendable, Equatable {
    case user
    case system
}

/// Супервизор управляемого процесса: единственная точка сериализации команд (R-10).
///
/// Явный конечный автомат: команда, пришедшая во время перехода, отклоняется,
/// очереди нет. Не более одного экземпляра процесса одновременно (FR-008).
/// Сигналы — только по токену экземпляра с подтверждённой принадлежностью.
/// После сбоя процесс сам не перезапускается (FR-014).
public actor Supervisor {
    /// Через сколько после `SIGINT` отправляется `SIGKILL` (FR-009).
    public static let killDelay: Duration = .seconds(5)
    /// Через сколько после начала остановка признаётся неудавшейся (FR-009, FR-057).
    public static let stopLimit: Duration = .seconds(6)

    public private(set) var status = SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil)

    private let recovery: Recovery
    private let makeSequence: @Sendable (String) -> LaunchSequence
    private let settings: any SettingsStore
    private let sender: any SignalSender
    private let inspector: any ProcessInspector
    private let preflight: any PreflightRunner
    private let logStore: any LogStore
    private let clock: any AppClock
    private let makeMarker: @Sendable () -> String
    private let makeOutput: @Sendable () -> any OutputConsumer
    private let onChange: @Sendable (SupervisorStatus) -> Void
    /// Экземпляр под управлением: события завершения и очистка записи привязаны к нему.
    private let binding: InstanceBinding
    /// Последовательности запуска блокируют поток до 10 секунд и идут вне актора.
    private let work = DispatchQueue(label: "local.wireproxy-manager.supervisor.launch")

    /// Команда выполняется: другие команды отклоняются.
    private var commandInFlight = false
    /// Сигналы остановки, доставленные экземпляру под управлением: не больше
    /// двух — `SIGINT` и `SIGKILL`. Относятся к экземпляру, а не к команде, и
    /// остаются после `Stop failed`: по ним отличается позднее завершение от
    /// сигнала приложения (`Stopped`, FR-053) от завершения по посторонней
    /// причине (сбой, FR-021). Исход самой команды передаётся отдельно —
    /// через `stopWaiter`.
    private var deliveredSignals: [ProcessSignal] = []
    /// Состояние после успешной остановки: при перезапуске сразу `Starting`.
    private var stateAfterStop: ProcessState = .stopped
    private var stopWaiter: CheckedContinuation<Bool, Never>?
    private var stopTimers: [any ClockTimer] = []
    /// Маркер запуска, итог которого ещё не получен, и событие завершения, пришедшее раньше итога.
    private var launchingMarker: String?
    private var earlyTermination: ProcessTermination?
    private var cancellation: LaunchCancellation?
    /// Выход из приложения разрешён либо готовится: новые команды не принимаются.
    private var isQuitting = false
    /// Завершение приложения запросила система: согласие она получит при любом
    /// исходе остановки (FR-059), поэтому запрет команд уже не снимается.
    private var quitGranted = false
    /// Остановка при выходе и её результат — общий для всех ожидающих запросов выхода.
    private var quitStop: Task<Bool, Never>?
    /// Остановка при выходе ждёт конца идущей команды. Ждёт только она, поэтому значение одно.
    private var idleWaiter: CheckedContinuation<Void, Never>?
    /// Подписка на завершение процесса, взятого под управление после сбоя приложения.
    private var exitSubscription: (any ProcessExitSubscription)?

    public init(
        makeSequence: @escaping @Sendable (String) -> LaunchSequence, settings: any SettingsStore,
        sender: any SignalSender, inspector: any ProcessInspector, preflight: any PreflightRunner,
        recordStore: any InstanceRecordStore, logStore: any LogStore, clock: any AppClock, recovery: Recovery,
        makeMarker: @escaping @Sendable () -> String = { UUID().uuidString },
        makeOutput: @escaping @Sendable () -> any OutputConsumer,
        onChange: @escaping @Sendable (SupervisorStatus) -> Void = { _ in }
    ) {
        self.recovery = recovery
        self.makeSequence = makeSequence
        self.settings = settings
        self.sender = sender
        self.inspector = inspector
        self.preflight = preflight
        self.logStore = logStore
        self.clock = clock
        self.makeMarker = makeMarker
        self.makeOutput = makeOutput
        self.onChange = onChange
        binding = InstanceBinding(store: recordStore)
    }

    // MARK: - Восстановление

    /// Восстановление управления при запуске приложения (FR-013).
    public func recover() async {
        guard beginCommand(when: binding.marker == nil) else { return }
        defer { endCommand() }
        _ = await checkPreviousProcess()
    }

    private enum PreviousProcess {
        /// Прежнего процесса нет: новый запуск разрешён.
        case none
        case adopted
        case unverifiable
    }

    /// Проверяет запись экземпляра: при запуске приложения и перед каждой командой Start (R-08).
    private func checkPreviousProcess() async -> PreviousProcess {
        let recovery = recovery
        // Код завершения восстановленного процесса недоступен.
        let onExit: @Sendable (String) -> Void = { [weak self] marker in
            Task { await self?.processTerminated(marker: marker, .unknown) }
        }
        let result = await offActor { recovery.recover(onExit: onExit) }
        switch result.outcome {
        case .nothing:
            return .none
        case .adopted(let process):
            let marker = process.identity.launchMarker
            guard let token = process.token, binding.begin(marker: marker), binding.confirm(marker: marker, token: token)
            else {
                result.subscription?.cancel()
                return .unverifiable
            }
            exitSubscription = result.subscription
            deliveredSignals = []
            update { $0.process = .running; $0.managed = process; $0.notice = nil }
            // Экземпляр привязан: событие завершения, пришедшее за время проверки, обрабатывается теперь.
            result.deliverHeldExit()
            return .adopted
        case .unverifiable:
            // Запись сохраняется, сигналов нет, новый экземпляр не запускается.
            update { $0.notice = .previousProcessUnverifiable }
            return .unverifiable
        }
    }

    // MARK: - Команды

    /// Start: из `Stopped` и `Failed`. Проверки перед запуском проходят заново (FR-047).
    public func start() async -> CommandResult {
        guard beginCommand(when: status.process == .stopped || status.process.isFailed) else { return .rejected }
        defer { endCommand() }
        // Прежний процесс проверяется перед каждой командой Start.
        switch await checkPreviousProcess() {
        case .none: break
        case .adopted: return .accepted
        case .unverifiable: return .rejected
        }
        guard !isQuitting, let binary = settings.string(for: .binaryPath), let config = settings.string(for: .configPath) else {
            return .rejected
        }
        update { $0.process = .starting; $0.notice = nil }
        let marker = makeMarker()
        let sequence = makeSequence(marker)
        await launch(marker: marker, cancellation: beginCancellation()) { cancellation, output, onTermination in
            sequence.start(
                binaryPath: binary, configPath: config, cancellation: cancellation, output: output, onTermination: onTermination)
        }
        return .accepted
    }

    /// Stop: только из `Running`.
    public func stop() async -> CommandResult {
        guard beginCommand(when: status.process == .running) else { return .rejected }
        defer { endCommand() }
        _ = await performStop()
        return .accepted
    }

    /// Restart: только из `Running`. Одна операция: подготовка с предварительной
    /// проверкой, остановка, проверка адресов, сверка файлов, запуск (FR-010).
    public func restart() async -> CommandResult {
        guard beginCommand(when: status.process == .running) else { return .rejected }
        defer { endCommand() }
        guard let binary = settings.string(for: .binaryPath), let config = settings.string(for: .configPath) else {
            return .rejected
        }
        // Подготовка идёт при работающем прежнем экземпляре: надпись остаётся `Running`.
        update { $0.isPreparingRestart = true; $0.notice = nil }
        let marker = makeMarker()
        let sequence = makeSequence(marker)
        // Отмена действует на всю операцию: и на подготовку, и на запуск.
        let cancellation = beginCancellation()
        let prepared = await offActor {
            sequence.prepare(binaryPath: binary, configPath: config, isCancelled: { cancellation.isCancelled })
        }
        update { $0.isPreparingRestart = false }
        // Выход отменяет ожидающий запуск; сбой прежнего экземпляра новый запуск не вызывает (FR-014).
        guard !isQuitting, status.process == .running else { return .accepted }
        let ready: LaunchSequence.PreparedLaunch
        switch prepared {
        case .success(let value): ready = value
        case .failure(.refused(let notice)):
            // Перезапуск отклонён: прежний экземпляр работает, сигналов нет.
            update { $0.notice = notice }
            return .accepted
        case .failure(.cancelled):
            return .accepted
        }
        // Новый экземпляр — только после успешной остановки прежнего (FR-057).
        stateAfterStop = .starting
        let stopped = await performStop()
        stateAfterStop = .stopped
        guard stopped else { return .accepted }
        guard !isQuitting else {
            // Выход отменил ожидающий запуск: прежний экземпляр остановлен, нового нет.
            update { $0.process = .stopped }
            return .accepted
        }
        await launch(marker: marker, cancellation: cancellation) { cancellation, output, onTermination in
            sequence.launch(ready, cancellation: cancellation, output: output, onTermination: onTermination)
        }
        return .accepted
    }

    /// Подготовка к завершению приложения (R-21); `true` — завершение разрешено.
    ///
    /// Ожидающий запуск отменяется, процесс проверки завершается (FR-066);
    /// работающий процесс останавливается. Неудавшаяся остановка отменяет выход
    /// по команде пользователя (FR-012); завершение по инициативе системы
    /// разрешается независимо от результата (FR-059).
    public func prepareToQuit(_ initiator: QuitInitiator) async -> Bool {
        isQuitting = true
        if initiator == .system { quitGranted = true }
        // Остановка при выходе одна: запросы, пришедшие за время её подготовки
        // и выполнения, ждут её и получают один общий результат.
        let stop = quitStop ?? Task { await self.stopForQuit() }
        quitStop = stop
        let stopped = await stop.value
        if stopped || initiator == .system { return true }
        // Выход пользователя отменён: приложение продолжает работать, выход можно
        // повторить. Если согласие на завершение дано системе, команды не принимаются.
        if !quitGranted { isQuitting = false }
        return false
    }

    /// Остановка при выходе; `true` — процесса под управлением нет.
    private func stopForQuit() async -> Bool {
        defer { quitStop = nil }
        if commandInFlight {
            // Отмена принимается до создания процесса либо после него (`LaunchCancellation`).
            cancellation?.cancel()
            preflight.cancel()
            await withCheckedContinuation { idleWaiter = $0 }
        }
        guard status.process == .running else { return true }
        commandInFlight = true
        let stopped = await performStop()
        endCommand()
        return stopped
    }

    // MARK: - Запуск

    /// Выполняет последовательность запуска вне актора и применяет её итог.
    private func launch(
        marker: String, cancellation: LaunchCancellation,
        _ run: @escaping @Sendable (
            _ cancellation: LaunchCancellation, _ output: any OutputConsumer,
            _ onTermination: @escaping @Sendable (ProcessTermination) -> Void
        ) -> LaunchSequence.Outcome
    ) async {
        guard binding.begin(marker: marker) else {
            update { $0.process = .failed(.launchError) }
            return
        }
        launchingMarker = marker
        earlyTermination = nil
        deliveredSignals = []
        let output = makeOutput()
        // Событие приходит с маркером своего экземпляра.
        let onTermination: @Sendable (ProcessTermination) -> Void = { [weak self] termination in
            Task { await self?.processTerminated(marker: marker, termination) }
        }
        let outcome = await offActor { run(cancellation, output, onTermination) }
        launchingMarker = nil

        switch outcome {
        case .launched(let process):
            if let token = process.token, binding.confirm(marker: marker, token: token) {
                update { $0.process = .running; $0.managed = process }
            } else {
                // Процесс завершился раньше, чем пришёл итог запуска.
                fail(with: earlyTermination ?? .unknown)
            }
        case .unconfirmed:
            if binding.marker == marker {
                // Процесс запущен, но принадлежность не подтверждена: токена нет, сигналов не будет.
                update { $0.process = .running; $0.managed = nil; $0.notice = .previousProcessUnverifiable }
            } else {
                fail(with: earlyTermination ?? .unknown)
            }
        case .refused(let notice):
            _ = binding.end(marker: marker)
            update { $0.process = .stopped; $0.notice = notice }
        case .launchError(let message):
            _ = binding.end(marker: marker)
            // Сначала состояние, затем запись: медленный диск не задерживает публикацию.
            let at = clock.wallTime()
            update { $0.process = .failed(.launchError) }
            logStore.appendMessage(message, createdAt: at)
        case .cancelled:
            _ = binding.end(marker: marker)
            update { $0.process = .stopped }
        }
        earlyTermination = nil
    }

    // MARK: - Остановка

    /// Останавливает процесс под управлением; `true` — процесс завершён.
    private func performStop() async -> Bool {
        // Без токена сигнал не отправляется: принадлежность не подтверждена (FR-015).
        guard let marker = binding.marker, let token = binding.token else {
            update { $0.notice = .stopFailed }
            return false
        }
        update { $0.process = .stopping; $0.notice = nil }
        switch sender.send(.interrupt, to: token) {
        case .delivered:
            noteDelivered(.interrupt)
        case .failed:
            update { $0.process = .running; $0.notice = .stopFailed }
            return false
        case .noSuchProcess:
            // Экземпляр уже завершился: остановка успешна после подтверждения отсутствия.
            if isAbsent(token) {
                finishStop(marker: marker)
                return true
            }
        }
        stopTimers = [
            clock.schedule(after: Self.killDelay) { [weak self] in Task { await self?.killTimerFired(marker: marker) } },
            clock.schedule(after: Self.stopLimit) { [weak self] in Task { await self?.stopLimitReached(marker: marker) } },
        ]
        // Событие завершения могло прийти, пока отправлялся сигнал.
        guard binding.marker == marker else { return true }
        return await withCheckedContinuation { stopWaiter = $0 }
    }

    /// Экземпляра с этим токеном больше нет: PID свободен либо у другого экземпляра.
    private func isAbsent(_ token: ProcessToken) -> Bool {
        switch inspector.token(forPID: token.pid) {
        case .success(let current): current.pidVersion != token.pidVersion
        case .failure(.noSuchProcess), .failure(.otherUser): true
        case .failure(.unavailable): false
        }
    }

    private func killTimerFired(marker: String) {
        guard status.process == .stopping, binding.marker == marker, let token = binding.token else { return }
        // «Нет такого процесса» — экземпляр уже завершился, а событие ещё не
        // обработано: остановка успешна после подтверждения отсутствия.
        switch sender.send(.kill, to: token) {
        case .delivered: noteDelivered(.kill)
        case .noSuchProcess: if isAbsent(token) { finishStop(marker: marker) }
        case .failed: break
        }
    }

    private func stopLimitReached(marker: String) {
        guard status.process == .stopping, binding.marker == marker else { return }
        // Событие завершения могло ещё не дойти: перед объявлением тайм-аута
        // проверяется, существует ли процесс.
        if let token = binding.token, isAbsent(token) {
            finishStop(marker: marker)
            return
        }
        cancelStopTimers()
        // Команда остановки не удалась. Фактическое состояние — процесс
        // работает; сообщение показано отдельно (FR-057). Доставленные сигналы
        // остаются за экземпляром: по ним оценивается его позднее завершение.
        update { $0.process = .running; $0.notice = .stopFailed }
        resumeStopWaiter(false)
    }

    /// Экземпляр завершён по команде приложения. Вызывается и в пределах
    /// команды остановки, и позже неё — когда процесс завершился от
    /// доставленного сигнала приложения уже после `Stop failed`. Во втором
    /// случае никто результата не ждёт: отменённые Restart и выход не возобновляются.
    private func finishStop(marker: String) {
        _ = binding.end(marker: marker)
        releaseExitSubscription()
        cancelStopTimers()
        deliveredSignals = []
        let next = stateAfterStop
        update { $0.process = next; $0.managed = nil; $0.notice = nil }
        resumeStopWaiter(true)
    }

    private func cancelStopTimers() {
        for timer in stopTimers { timer.cancel() }
        stopTimers = []
    }

    private func resumeStopWaiter(_ stopped: Bool) {
        stopWaiter?.resume(returning: stopped)
        stopWaiter = nil
    }

    // MARK: - Завершение процесса

    /// Событие завершения экземпляра с этим маркером. Запоздавшее событие
    /// другого экземпляра ничего не меняет.
    private func processTerminated(marker: String, _ termination: ProcessTermination) {
        if launchingMarker == marker {
            // Итог запуска ещё не получен: событие учитывается при его применении.
            guard binding.end(marker: marker) else { return }
            earlyTermination = termination
            return
        }
        guard binding.marker == marker else { return }
        if status.process == .stopping || followsDeliveredSignal(termination) {
            // Завершение по команде приложения, включая принудительное, — `Stopped` (FR-053).
            finishStop(marker: marker)
        } else {
            _ = binding.end(marker: marker)
            releaseExitSubscription()
            deliveredSignals = []
            fail(with: termination)
        }
    }

    /// Сигнал доставлен экземпляру; повторная остановка того же экземпляра списка не удлиняет.
    private func noteDelivered(_ signal: ProcessSignal) {
        if !deliveredSignals.contains(signal) { deliveredSignals.append(signal) }
    }

    /// Завершение после команды остановки: вызвано ли оно сигналом, который
    /// приложение доставило экземпляру. Завершение по сигналу, которого
    /// приложение не доставляло, — посторонняя причина. Выход с кодом может
    /// быть результатом остановки, только если экземпляру доставлен `SIGINT`.
    /// Неизвестная причина источника не называет: раз сигнал остановки
    /// доставлен, такое завершение считается остановкой.
    private func followsDeliveredSignal(_ termination: ProcessTermination) -> Bool {
        guard !deliveredSignals.isEmpty else { return false }
        switch termination {
        case .signaled(let signal): return deliveredSignals.contains { $0.number == signal }
        // С кодом процесс выходит, обработав `SIGINT`; от одного `SIGKILL` выхода с кодом не бывает.
        case .exited: return deliveredSignals.contains(.interrupt)
        case .unknown: return true
        }
    }

    private func releaseExitSubscription() {
        exitSubscription?.cancel()
        exitSubscription = nil
    }

    /// Завершение не по команде приложения — сбой с причиной (FR-021).
    private func fail(with termination: ProcessTermination) {
        let reason: ProcessFailureReason
        let cause: ProcessExitCause?
        switch termination {
        case .exited(let code): (reason, cause) = (.exitCode(code), .exitCode(code))
        case .signaled(let signal): (reason, cause) = (.signal(signal), .signal(signal))
        case .unknown: (reason, cause) = (.unknown, nil)
        }
        // Сначала состояние, затем запись: медленный диск не задерживает публикацию.
        let at = clock.wallTime()
        update { $0.process = .failed(reason); $0.managed = nil }
        logStore.appendMessage(.processCrashed(cause), createdAt: at)
    }

    // MARK: - Служебное

    /// Обход состояния для описи (R-19, SC-023) выполняется внутри актора:
    /// чтение хранимых значений снаружи было бы гонкой с идущей командой.
    /// Приложение этот метод не вызывает.
    public func inspectState<Report: Sendable>(_ body: @Sendable (Supervisor) -> Report) -> Report {
        body(self)
    }

    private func beginCommand(when allowed: Bool) -> Bool {
        guard allowed, !commandInFlight, !isQuitting else { return false }
        commandInFlight = true
        return true
    }

    /// Признак отмены ожидающего запуска текущей команды; снимается вместе с ней.
    private func beginCancellation() -> LaunchCancellation {
        let cancellation = LaunchCancellation()
        self.cancellation = cancellation
        return cancellation
    }

    private func endCommand() {
        commandInFlight = false
        cancellation = nil
        idleWaiter?.resume()
        idleWaiter = nil
    }

    private func update(_ change: (inout SupervisorStatus) -> Void) {
        var next = status
        change(&next)
        guard next != status else { return }
        status = next
        onChange(next)
    }

    private func offActor<Value: Sendable>(_ body: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            work.async { continuation.resume(returning: body()) }
        }
    }
}

extension ProcessState {
    /// Состояние «Сбой» в любом варианте.
    public var isFailed: Bool {
        if case .failed = self { true } else { false }
    }
}
