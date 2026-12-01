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

    /// Выполняет девять шагов запуска. Вызов возвращается после подтверждения
    /// принадлежности либо отказа; причина завершения процесса придёт в
    /// `onTermination`. Процесс проверки и управляемый процесс получают одни и
    /// те же байты снимка и одни и те же переменные конфигурации.
    public func start(
        binaryPath: String, configPath: String, output: any OutputConsumer,
        onTermination: @escaping @Sendable (ProcessTermination) -> Void
    ) -> Outcome {
        // Канонический путь: с ним сверяется путь исполняемого файла процесса (R-08).
        let executable = canonicalPath(binaryPath) ?? binaryPath

        // Шаги 1 — 5: снимок, предварительная проверка, адреса, сверка файлов.
        var rejection: OperationNotice?
        let prepared = preparation.run(configPath: configPath) { snapshot in
            let request = PreflightRequest(
                executablePath: executable, snapshot: snapshot.canonicalText, environment: snapshot.environment,
                workingDirectory: workingDirectory)
            if let message = preflight.run(request).refusalMessage(configPath: configPath, executablePath: executable) {
                rejection = .configurationRefused(message)
                return false
            }
            logStore.appendMessage(.configurationValidated, createdAt: clock.wallTime())

            // `Config OK` адреса не подтверждает: их проверяет приложение.
            let occupied = addressProbe.occupied(among: snapshot.listenAddresses)
            guard occupied.isEmpty else {
                rejection = .proxyAddressUnavailable(
                    occupied.compactMap { address in
                        IPAddress(address.host).map { SocketEndpoint(address: $0, port: address.port) }
                    })
                return false
            }
            return true
        }
        let snapshot: ConfigSnapshot
        switch prepared {
        case .ready(let ready): snapshot = ready
        case .refused(let refusal): return .refused(.configurationRefused(refusal.message))
        case .stopped: return .refused(rejection ?? .configurationRefused(.configurationRejected(nil)))
        }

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
        let launched: LaunchedProcess
        do {
            launched = try launcher.launch(request, output: output) { termination.deliver($0) }
        } catch {
            _ = try? recordStore.remove(ifLaunchMarkerIs: marker)
            guard let systemError = error.error, let file = FilePath(executable) else { return .launchError(.launchFailed(nil)) }
            return .launchError(.launchFailed(LaunchFailureDetails(executable: file, error: systemError)))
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

/// Событие завершения процесса, удерживаемое до окончания последовательности
/// запуска. Обработчик принадлежит одному запуску, поэтому событие остаётся
/// привязанным к своему экземпляру.
private final class DeferredTermination: Sendable {
    private struct State {
        var isReleased = false
        var held: ProcessTermination?
    }

    private let state = Mutex(State())
    private let handler: @Sendable (ProcessTermination) -> Void

    init(_ handler: @escaping @Sendable (ProcessTermination) -> Void) {
        self.handler = handler
    }

    /// Событие от запуска процесса: до окончания последовательности удерживается.
    func deliver(_ termination: ProcessTermination) {
        let passes = state.withLock { state -> Bool in
            if !state.isReleased { state.held = termination }
            return state.isReleased
        }
        if passes { handler(termination) }
    }

    /// Последовательность окончена: удержанное событие передаётся, следующие идут сразу.
    func release() {
        let held = state.withLock { state -> ProcessTermination? in
            state.isReleased = true
            defer { state.held = nil }
            return state.held
        }
        if let held { handler(held) }
    }
}
