/// Решение при запуске приложения по исходу блокировки единственного
/// экземпляра (R-09). Принимается до создания значка и до любого обращения к
/// записи экземпляра и логам.
public enum StartupDecision: Sendable, Equatable {
    /// Блокировка получена: запуск продолжается.
    case proceed
    /// Блокировка занята другим экземпляром: копия завершается без сообщения и окон (FR-042).
    case exitSilently
    /// Системная ошибка: показывается сообщение каталога, приложение завершается.
    case exitWithMessage(DiagnosticMessage)

    /// Одна попытка получить блокировку; повторов нет.
    public static func evaluate(lock: any InstanceLock, lockFilePath: String) -> StartupDecision {
        switch lock.acquire() {
        case .acquired:
            return .proceed
        case .busy:
            return .exitSilently
        case .systemError(let code):
            // Код блокировки — код ошибки POSIX. Без кода или пути — общее сообщение без полей (R-26).
            guard let code, let lockFile = FilePath(lockFilePath) else {
                return .exitWithMessage(.singleInstanceCheckFailed(nil))
            }
            let details = SingleInstanceFailureDetails(
                lockFile: lockFile, error: SystemErrorInfo(category: .posix, code: code))
            return .exitWithMessage(.singleInstanceCheckFailed(details))
        }
    }

    /// Код завершения приложения; `nil`, если запуск продолжается.
    public var exitCode: Int32? {
        switch self {
        case .proceed: nil
        case .exitSilently: 0
        case .exitWithMessage: 1
        }
    }

    /// Сообщение, которое показывается перед завершением.
    public var message: DiagnosticMessage? {
        if case .exitWithMessage(let message) = self { message } else { nil }
    }

    /// Выполняет продолжение запуска — чтение записи экземпляра, восстановление
    /// управления, создание значка — только если запуск продолжается.
    public func whenProceeding(_ continuation: () throws -> Void) rethrows {
        if self == .proceed {
            try continuation()
        }
    }
}
