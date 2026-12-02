import Foundation

/// Что нужно для предварительной проверки снимка самим wireproxy (R-06).
public struct PreflightRequest: Sendable, Equatable {
    public var executablePath: String
    /// Канонический снимок: те же байты получит управляемый процесс.
    public var snapshot: Data
    /// Служебные переменные конфигурации; маркера экземпляра среди них нет.
    public var environment: [String: String]
    public var workingDirectory: String

    public init(executablePath: String, snapshot: Data, environment: [String: String], workingDirectory: String) {
        self.executablePath = executablePath
        self.snapshot = snapshot
        self.environment = environment
        self.workingDirectory = workingDirectory
    }
}

/// Порт предварительной проверки: отдельный кратковременный процесс
/// `wireproxy -n -c /dev/stdin`. Вызов возвращается, когда процесс завершился
/// либо был завершён по истечении предела времени.
public protocol PreflightRunner: Sendable {
    /// `isCancelled` — признак отмены ожидающего запуска (FR-066). Проверка
    /// учитывает его до запуска своего процесса и сразу после получения его
    /// токена: отмена, пришедшая раньше, чем токен стал известен, не теряется.
    func run(_ request: PreflightRequest, isCancelled: @Sendable () -> Bool) -> PreflightResult

    /// Завершает идущий процесс проверки: выход из приложения отменяет
    /// ожидающий запуск (FR-066). Если проверка не идёт, ничего не делает.
    func cancel()
}

extension PreflightRunner {
    /// Проверка без отмены.
    public func run(_ request: PreflightRequest) -> PreflightResult {
        run(request, isCancelled: { false })
    }
}
