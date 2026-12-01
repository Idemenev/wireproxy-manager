/// Причина сбоя процесса (FR-021, FR-055).
public enum ProcessFailureReason: Sendable, Hashable {
    case exitCode(Int32)
    case signal(Int32)
    /// Завершился восстановленный процесс: статус недоступен.
    case unknown
    /// Не удалось запустить процесс либо сохранить запись намерения.
    case launchError
}

/// Состояние управляемого процесса (data-model.md `ProcessState`). Переходы
/// между состояниями выполняет супервизор.
public enum ProcessState: Sendable, Hashable {
    case stopped
    case starting
    case running
    case stopping
    case failed(ProcessFailureReason)

    /// Надпись состояния в меню (contracts/ui.md).
    public var label: String {
        switch self {
        case .stopped: "Stopped"
        case .starting: "Starting"
        case .running: "Running"
        case .stopping: "Stopping"
        case .failed(.exitCode(let code)): "Failed (exit code: \(code))"
        case .failed(.signal(let signal)): "Failed (signal: \(signal))"
        case .failed(.unknown): "Failed (unknown reason)"
        case .failed(.launchError): "Failed (launch error)"
        }
    }
}
