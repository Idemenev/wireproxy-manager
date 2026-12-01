import Foundation

/// Что нужно для запуска процесса (R-06). Процесс получает ровно эти
/// аргументы и ровно это окружение; из окружения приложения не наследуется ничего.
public struct ProcessLaunchRequest: Sendable, Equatable {
    public var executablePath: String
    public var arguments: [String]
    public var environment: [String: String]
    /// Байты, которые процесс получит через stdin: канонический снимок.
    public var standardInput: Data
    public var workingDirectory: String

    public init(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        standardInput: Data,
        workingDirectory: String
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.environment = environment
        self.standardInput = standardInput
        self.workingDirectory = workingDirectory
    }
}

/// Причина завершения процесса (R-06).
public enum ProcessTermination: Sendable, Equatable {
    case exited(code: Int32)
    case signaled(signal: Int32)
    /// Код недоступен: процесс восстановлен после сбоя приложения (R-08).
    case unknown
}

/// Процесс не удалось запустить. Из системной ошибки остаётся только код (R-26).
public struct ProcessLaunchFailure: Error, Sendable, Equatable {
    public var systemErrorCode: Int32?

    public init(systemErrorCode: Int32?) {
        self.systemErrorCode = systemErrorCode
    }
}

/// Порт запуска управляемого процесса (R-06, R-07).
public protocol ProcessLauncher: Sendable {
    /// Запускает процесс и возвращает его PID. Вывод процесса передаётся в `output`,
    /// причина завершения — в `onTermination`, один раз.
    func launch(
        _ request: ProcessLaunchRequest,
        output: any OutputConsumer,
        onTermination: @escaping @Sendable (ProcessTermination) -> Void
    ) throws(ProcessLaunchFailure) -> Int32
}
