/// Итог предварительной проверки `wireproxy -n -c /dev/stdin` (R-03, R-06,
/// data-model.md `PreflightResult`). Вывод процесса проверки в итог не входит.
public enum PreflightResult: Sendable, Equatable {
    /// Код завершения 0 и вывод из одной строки `Config OK`.
    case accepted
    /// Любой другой код или вывод либо завершение по сигналу.
    case rejected(ProcessExitCause)
    /// Процесс не завершился за отведённое время и был завершён.
    case timedOut
    /// Процесс не удалось запустить.
    case notStarted(SystemErrorInfo?)

    /// Собственное сообщение приложения об отказе (R-26); `nil`, если снимок принят.
    public func refusalMessage(configPath: String, executablePath: String) -> DiagnosticMessage? {
        switch self {
        case .accepted:
            return nil
        case .rejected(let cause):
            return .configurationRejected(FilePath(configPath).map { PreflightRejectionDetails(configFile: $0, cause: cause) })
        case .timedOut:
            return .configurationCheckTimedOut(configFile: FilePath(configPath))
        case .notStarted(let error):
            guard let error, let executable = FilePath(executablePath) else { return .configurationCheckNotStarted(nil) }
            return .configurationCheckNotStarted(LaunchFailureDetails(executable: executable, error: error))
        }
    }
}
