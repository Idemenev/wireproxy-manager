import Foundation
import Synchronization

/// Последовательность запуска управляемого процесса
/// (contracts/process-launch.md, «Последовательность запуска»; R-03, R-06, R-08).
public struct LaunchSequence: Sendable {
    public enum Outcome: Sendable, Equatable {
        /// Процесс запущен, принадлежность подтверждена.
        case launched(ManagedProcess)
        /// Запуск отклонён до запуска процесса: состояние `Stopped` и сообщение.
        case refused(OperationNotice)
        /// Не удалось сохранить запись намерения либо запустить процесс: `Failed (launch error)`.
        case launchError(DiagnosticMessage)
        /// Процесс запущен, но принадлежность не подтверждена: сигналов нет, запись сохраняется.
        case unconfirmed(OwnershipCheck)
        /// Запуск отменён до запуска процесса: записи экземпляра и процесса нет (FR-066).
        case cancelled
    }

    /// Итог подготовки: снимок, прошедший предварительную проверку (шаги 1 — 3).
    public struct PreparedLaunch: Sendable, Equatable {
        public let snapshot: ConfigSnapshot
        /// Канонический путь исполняемого файла.
        public let executablePath: String
        public let configPath: String
    }

    /// Почему подготовка не дала снимка.
    public enum PreparationFailure: Error, Sendable, Equatable {
        /// Конфигурация либо предварительная проверка отклонены.
        case refused(OperationNotice)
        /// Запуск отменён выходом из приложения до окончания подготовки (FR-066).
        case cancelled
    }

    /// Сколько раз проверяется принадлежность запущенного процесса.
    public static let confirmationAttempts = 20

    private let preparation: ConfigPreparation
    private let preflight: any PreflightRunner
    private let addressProbe: any AddressProbe
    private let recordStore: any InstanceRecordStore
    private let launcher: any ProcessLauncher
    private let inspector: any ProcessInspector
    private let logStore: any LogStore
    private let clock: any AppClock
    private let currentUserID: UInt32
    private let workingDirectory: String
    private let canonicalPath: @Sendable (String) -> String?
    private let makeMarker: @Sendable () -> String
    private let pause: @Sendable () -> Void

    public init(
        preparation: ConfigPreparation, preflight: any PreflightRunner, addressProbe: any AddressProbe,
        recordStore: any InstanceRecordStore, launcher: any ProcessLauncher, inspector: any ProcessInspector,
        logStore: any LogStore, clock: any AppClock, currentUserID: UInt32, workingDirectory: String,
        canonicalPath: @escaping @Sendable (String) -> String?,
        makeMarker: @escaping @Sendable () -> String = { UUID().uuidString },
        pause: @escaping @Sendable () -> Void = {}
    ) {
        self.preparation = preparation
        self.preflight = preflight
        self.addressProbe = addressProbe
        self.recordStore = recordStore
        self.launcher = launcher
        self.inspector = inspector
        self.logStore = logStore
        self.clock = clock
        self.currentUserID = currentUserID
        self.workingDirectory = workingDirectory
        self.canonicalPath = canonicalPath
        self.makeMarker = makeMarker
        self.pause = pause
    }

    /// Подготовка: шаги 1 — 3 — снимок с окружением и предварительная проверка.
    /// При перезапуске выполняется до остановки прежнего экземпляра.
    /// `isCancelled` — отмена ожидающего запуска (FR-066): после неё процесс
    /// проверки не запускается, а проверка, завершённая из-за отмены, отказом
    /// конфигурации не считается.
    public func prepare(
        binaryPath: String, configPath: String, isCancelled: @Sendable () -> Bool = { false }
    ) -> Result<PreparedLaunch, PreparationFailure> {
        // Канонический путь: с ним сверяется путь исполняемого файла процесса (R-08).
        let executable = canonicalPath(binaryPath) ?? binaryPath
        let snapshot: ConfigSnapshot
        switch preparation.snapshot(configPath: configPath) {
        case .success(let built): snapshot = built
        case .failure(let refusal): return .failure(.refused(.configurationRefused(refusal.message)))
        }
        if isCancelled() { return .failure(.cancelled) }
        let request = PreflightRequest(
            executablePath: executable, snapshot: snapshot.canonicalText, environment: snapshot.environment,
            workingDirectory: workingDirectory)
        let result = preflight.run(request, isCancelled: isCancelled)
        if isCancelled() { return .failure(.cancelled) }
        if let message = result.refusalMessage(configPath: configPath, executablePath: executable) {
            // Отказ записывается сообщением каталога; вывод процесса проверки не сохраняется (R-03, R-26).
            logStore.appendMessage(message, createdAt: clock.wallTime())
            return .failure(.refused(.configurationRefused(message)))
        }
        logStore.appendMessage(.configurationValidated, createdAt: clock.wallTime())
        return .success(PreparedLaunch(snapshot: snapshot, executablePath: executable, configPath: configPath))
    }

    /// Выполняет девять шагов запуска. Вызов возвращается после подтверждения
    /// принадлежности либо отказа; причина завершения процесса придёт в
    /// `onTermination`. Процесс проверки и управляемый процесс получают одни и
    /// те же байты снимка и одни и те же переменные конфигурации.
    public func start(
        binaryPath: String, configPath: String, cancellation: LaunchCancellation = LaunchCancellation(),
        output: any OutputConsumer, onTermination: @escaping @Sendable (ProcessTermination) -> Void
    ) -> Outcome {
        switch prepare(binaryPath: binaryPath, configPath: configPath, isCancelled: { cancellation.isCancelled }) {
        case .success(let prepared):
            return launch(prepared, cancellation: cancellation, output: output, onTermination: onTermination)
        case .failure(.refused(let notice)):
            return .refused(notice)
        case .failure(.cancelled):
            return .cancelled
        }
    }

    /// Запуск подготовленного снимка: шаги 4 — 9. Если сверка файлов
    /// обнаружила изменение, шаги 1 — 4 повторяются с новым снимком, не более
    /// трёх раз. Отмена проверяется до записи намерения, а после её сохранения
    /// решение о создании процесса принимается на границе запуска
    /// `LaunchCancellation`: отмена, принятая до границы, не оставляет ни
    /// записи, ни процесса (FR-066).
    public func launch(
        _ prepared: PreparedLaunch, cancellation: LaunchCancellation = LaunchCancellation(), output: any OutputConsumer,
        onTermination: @escaping @Sendable (ProcessTermination) -> Void
    ) -> Outcome {
        let isCancelled: @Sendable () -> Bool = { cancellation.isCancelled }
        var prepared = prepared
        var attempt = 1
        while true {
            if isCancelled() { return .cancelled }
            // Шаг 4. `Config OK` адреса не подтверждает: их проверяет приложение.
            let occupied = addressProbe.occupied(among: prepared.snapshot.listenAddresses)
            guard occupied.isEmpty else {
                return .refused(
                    .proxyAddressUnavailable(
                        occupied.compactMap { address in
                            IPAddress(address.host).map { SocketEndpoint(address: $0, port: address.port) }
                        }))
            }
            // Шаг 5: сверка файлов с проверенными.
            if preparation.isUnchanged(prepared.snapshot) { break }
            guard attempt < ConfigPreparation.attempts else {
                let refusal = ConfigRefusal(.changedAfterCheckRepeatedly, file: prepared.configPath)
                return .refused(.configurationRefused(refusal.message))
            }
            attempt += 1
            switch prepare(binaryPath: prepared.executablePath, configPath: prepared.configPath, isCancelled: isCancelled) {
            case .success(let again): prepared = again
            case .failure(.refused(let notice)): return .refused(notice)
            case .failure(.cancelled): return .cancelled
            }
        }
        if isCancelled() { return .cancelled }
        let snapshot = prepared.snapshot
        let executable = prepared.executablePath

        // Шаг 6: запись намерения — до запуска. Не сохранена — процесс не запускается.
        guard let session = inspector.bootSessionUUID() else { return .launchError(.launchFailed(nil)) }
        let marker = makeMarker()
        let record = InstanceRecord.launching(
            bootSessionUUID: session, launchMarker: marker, executablePath: executable, listeners: snapshot.listeners,
            proxies: snapshot.proxies.map {
                InstanceRecord.Proxy(
                    kind: $0.kind, host: $0.host, port: $0.port, usernameVariable: $0.credentialVariables?.username,
                    passwordVariable: $0.credentialVariables?.password)
            })
        do {
            try recordStore.save(record)
        } catch {
            // Запись этого запуска могла успеть появиться: процесса под неё нет.
            _ = try? recordStore.remove(ifLaunchMarkerIs: marker)
            return .launchError(.launchFailed(nil))
        }
        // Шаг 7: тот же снимок, те же переменные конфигурации и маркер экземпляра.
        var environment = snapshot.environment
        environment[OwnershipVerifier.markerVariable] = marker
        let request = ProcessLaunchRequest(
            executablePath: executable, arguments: ["-c", "/dev/stdin"], environment: environment,
            standardInput: snapshot.canonicalText, workingDirectory: workingDirectory)
        // Событие завершения, пришедшее до конца последовательности, передаётся
        // вызывающей стороне только после её окончания: иначе запись, убранная
        // по этому событию, была бы сохранена заново на шаге 9.
        let termination = DeferredTermination(onTermination)
        defer { termination.release() }
        // Граница запуска: отмена могла прийти, пока сохранялась запись.
        let created: LaunchedProcess?
        do {
            created = try cancellation.unlessCancelled { () throws(ProcessLaunchFailure) -> LaunchedProcess in
                try launcher.launch(request, output: output) { termination.deliver($0) }
            }
        } catch {
            _ = try? recordStore.remove(ifLaunchMarkerIs: marker)
            guard let systemError = error.error, let file = FilePath(executable) else { return .launchError(.launchFailed(nil)) }
            return .launchError(.launchFailed(LaunchFailureDetails(executable: file, error: systemError)))
        }
        guard let launched = created else {
            // Отмена принята до границы: процесс не создан, запись убирается —
            // только своя, по маркеру этого запуска.
            _ = try? recordStore.remove(ifLaunchMarkerIs: marker)
            return .cancelled
        }
        if let diagnostic = launched.outputDiagnostic {
            logStore.appendMessage(diagnostic, createdAt: clock.wallTime())
        }

        // Шаг 8: принадлежность — по маркеру в окружении запущенного процесса.
        let verifier = OwnershipVerifier(inspector: inspector, currentUserID: currentUserID)
        var check = verifier.check(record)
        for _ in 1..<Self.confirmationAttempts where check == .absent || check == .unavailable {
            pause()
            check = verifier.check(record)
        }
        guard case .own(let owned) = check else { return .unconfirmed(check) }
        // Маркер у другого процесса, чем запущенный, — противоречие признаков.
        guard owned.token.pid == launched.pid else { return .unconfirmed(.ambiguous) }

        // Шаг 9: запись дополнена. Если дополнить её не удалось, остаётся
        // запись намерения: по ней процесс находится по маркеру.
        let running = record.running(
            pid: owned.token.pid, pidVersion: owned.token.pidVersion, processStartTime: owned.traits.startTime)
        let completed = (try? recordStore.save(running)) != nil
        let startTime = owned.traits.startTime
        return .launched(
            ManagedProcess(
                identity: completed ? running : record, token: owned.token, origin: .launched,
                startedAt: Date(timeIntervalSince1970: Double(startTime.seconds) + Double(startTime.microseconds) / 1_000_000),
                listeners: snapshot.listeners, proxies: snapshot.proxies, output: .receiving))
    }
}

/// Событие завершения процесса, удерживаемое до окончания операции над его
/// экземпляром: последовательности запуска либо взятия под управление при
/// восстановлении. Обработчик принадлежит одному экземпляру, поэтому событие
/// остаётся привязанным к нему. Тип виден тестам пакета: его снимок состояния
/// сверяется с описью (R-19).
package final class DeferredTermination: Sendable {
    private struct State {
        var isReleased = false
        var held: ProcessTermination?
    }

    private let state = Mutex(State())
    private let handler: @Sendable (ProcessTermination) -> Void

    package init(_ handler: @escaping @Sendable (ProcessTermination) -> Void) {
        self.handler = handler
    }

    /// Событие завершения: до окончания операции удерживается.
    package func deliver(_ termination: ProcessTermination) {
        let passes = state.withLock { state -> Bool in
            if !state.isReleased { state.held = termination }
            return state.isReleased
        }
        if passes { handler(termination) }
    }

    /// Операция окончена: удержанное событие передаётся, следующие идут сразу.
    package func release() {
        let held = state.withLock { state -> ProcessTermination? in
            state.isReleased = true
            defer { state.held = nil }
            return state.held
        }
        if let held { handler(held) }
    }
}

extension DeferredTermination: StoredStateReporting {
    /// Одно удержанное событие и признак окончания операции (R-19).
    package var storedState: [(name: String, value: Any)] {
        state.withLock { [("isReleased", $0.isReleased), ("held", $0.held as Any)] }
    }
}
