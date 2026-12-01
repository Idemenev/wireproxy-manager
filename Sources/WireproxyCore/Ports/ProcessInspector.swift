/// Audit token экземпляра процесса: единственный способ адресовать сигнал (R-08).
/// Содержимое формирует адаптер; логика сравнивает токены и версию PID.
public struct ProcessToken: Sendable, Hashable {
    public var pid: Int32
    /// Меняется при каждом создании процесса и при `exec`.
    public var pidVersion: Int32
    /// Исходные слова токена; логика их не разбирает.
    public var words: [UInt32]

    public init(pid: Int32, pidVersion: Int32, words: [UInt32]) {
        self.pid = pid
        self.pidVersion = pidVersion
        self.words = words
    }
}

/// Почему сведения о процессе не получены. Первые два случая — определённый
/// ответ системы и означают «отсутствует»; третий — «сведения недоступны» (R-08).
public enum ProcessLookupFailure: Error, Sendable, Equatable {
    case noSuchProcess
    case otherUser
    case unavailable(systemErrorCode: Int32?)
}

/// Время старта процесса с микросекундами.
public struct ProcessStartTime: Sendable, Hashable {
    public var seconds: Int64
    public var microseconds: Int32

    public init(seconds: Int64, microseconds: Int32) {
        self.seconds = seconds
        self.microseconds = microseconds
    }
}

/// Признаки процесса, по которым подтверждается принадлежность (R-08).
public struct ProcessTraits: Sendable, Equatable {
    public var environment: [String: String]
    /// Канонический путь исполняемого файла.
    public var executablePath: String
    public var userID: UInt32
    public var startTime: ProcessStartTime

    public init(environment: [String: String], executablePath: String, userID: UInt32, startTime: ProcessStartTime) {
        self.environment = environment
        self.executablePath = executablePath
        self.userID = userID
        self.startTime = startTime
    }
}

/// Порт сведений о процессах (R-08).
public protocol ProcessInspector: Sendable {
    func token(forPID pid: Int32) -> Result<ProcessToken, ProcessLookupFailure>

    func traits(forPID pid: Int32) -> Result<ProcessTraits, ProcessLookupFailure>

    /// PID процессов текущего пользователя, запущенных из этого исполняемого файла:
    /// кандидаты для записи в состоянии `launching`.
    func processIDs(executablePath: String) -> Result<[Int32], ProcessLookupFailure>

    /// Идентификатор сеанса загрузки системы; `nil`, если система его не дала.
    func bootSessionUUID() -> String?
}
