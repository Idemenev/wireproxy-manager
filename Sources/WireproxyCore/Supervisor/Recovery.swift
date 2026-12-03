import Foundation

/// Восстановление управления при запуске приложения по записи экземпляра (R-08, FR-013).
public struct Recovery: Sendable {
    /// Сколько раз проверяется принадлежность при итоге «сведения недоступны».
    public static let attempts = 3

    public enum Outcome: Sendable, Equatable {
        /// Прежнего процесса нет: Start разрешён.
        case nothing
        /// Свой процесс взят под управление.
        case adopted(ManagedProcess)
        /// Прежний процесс не удаётся проверить: запись сохраняется, сигналов нет, Start отклоняется.
        case unverifiable
    }

    public struct Result: Sendable {
        public var outcome: Outcome
        /// Подписка на завершение процесса, взятого под управление.
        public var subscription: (any ProcessExitSubscription)?
        /// Событие завершения, пришедшее раньше, чем экземпляр привязан, удерживается здесь.
        var exit: DeferredTermination?

        /// Экземпляр привязан: удержанное событие завершения передаётся
        /// обработчику, следующие идут сразу. Если процесс под управление не
        /// взят, вызов не делается и событие не доставляется.
        public func deliverHeldExit() {
            exit?.release()
        }
    }

    private let recordStore: any InstanceRecordStore
    private let inspector: any ProcessInspector
    private let exitWatcher: any ProcessExitWatcher
    private let currentUserID: UInt32
    private let pause: @Sendable () -> Void

    /// `pause` — пауза 0,5 секунды между повторами проверки.
    public init(
        recordStore: any InstanceRecordStore, inspector: any ProcessInspector, exitWatcher: any ProcessExitWatcher,
        currentUserID: UInt32, pause: @escaping @Sendable () -> Void
    ) {
        self.recordStore = recordStore
        self.inspector = inspector
        self.exitWatcher = exitWatcher
        self.currentUserID = currentUserID
        self.pause = pause
    }

    /// Проверяет запись экземпляра и принадлежность прежнего процесса.
    /// `onExit` получает маркер экземпляра, когда процесс, взятый под
    /// управление, завершается, — но не раньше вызова `deliverHeldExit` у
    /// результата: до него событие удерживается, чтобы не прийти к ещё не
    /// привязанному экземпляру. Вызов может ждать паузы между повторами.
    public func recover(onExit: @escaping @Sendable (String) -> Void) -> Result {
        let record: InstanceRecord
        switch recordStore.read() {
        case .absent:
            // Система подтвердила, что файла записи нет: процесса под управлением нет.
            return Result(outcome: .nothing, subscription: nil)
        case .unavailable:
            // Файл есть, но не читается либо не разбирается: запись не трогается.
            return Result(outcome: .unverifiable, subscription: nil)
        case .record(let stored):
            record = stored
        }
        let marker = record.launchMarker
        // Подписка на завершение создаётся до подтверждения принадлежности;
        // событие удерживается до решения о взятии под управление.
        let exit = DeferredTermination { _ in onExit(marker) }
        var subscription = record.pid.map { pid in exitWatcher.watch(pid: pid) { exit.deliver(.unknown) } }

        let verifier = OwnershipVerifier(inspector: inspector, currentUserID: currentUserID)
        var check = verifier.check(record)
        for _ in 1..<Self.attempts where check == .unavailable {
            pause()
            check = verifier.check(record)
        }

        switch check {
        case .own(let owned):
            if subscription == nil {
                subscription = exitWatcher.watch(pid: owned.token.pid) { exit.deliver(.unknown) }
            }
            let running = record.running(
                pid: owned.token.pid, pidVersion: owned.token.pidVersion, processStartTime: owned.traits.startTime)
            let completed = running == record || (try? recordStore.save(running)) != nil
            let startTime = owned.traits.startTime
            let process = ManagedProcess(
                identity: completed ? running : record, token: owned.token, origin: .adopted,
                startedAt: Date(timeIntervalSince1970: Double(startTime.seconds) + Double(startTime.microseconds) / 1_000_000),
                // Адреса — из записи: текущая конфигурация и настройки не используются (FR-067).
                listeners: record.listeners,
                proxies: record.proxies.map { proxy in
                    let hasVariables = proxy.usernameVariable != nil || proxy.passwordVariable != nil
                    return ProxyEndpoint(
                        kind: proxy.kind, host: proxy.host, port: proxy.port,
                        // Учётные данные — из окружения самого процесса: итог проверки принадлежности «свой».
                        credentials: CheckParameters.recoveredCredentials(of: proxy, from: owned.traits.environment),
                        credentialVariables: hasVariables
                            ? ProxyCredentialVariables(username: proxy.usernameVariable, password: proxy.passwordVariable) : nil)
                },
                // Вывод восстановленного процесса недоступен до его перезапуска (FR-070).
                output: .unavailableUntilRestart)
            return Result(outcome: .adopted(process), subscription: subscription, exit: exit)
        case .absent:
            subscription?.cancel()
            // Запись удаляется только при итоге «отсутствует».
            _ = try? recordStore.remove(ifLaunchMarkerIs: marker)
            return Result(outcome: .nothing, subscription: nil)
        case .unavailable, .ambiguous:
            subscription?.cancel()
            return Result(outcome: .unverifiable, subscription: nil)
        }
    }
}
