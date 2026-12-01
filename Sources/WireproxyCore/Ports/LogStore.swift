import Foundation

/// Источник записи лога, виден в окне логов (FR-054).
public enum LogSource: String, Sendable, Hashable {
    case wireproxy
    case manager
}

/// Запись, прочитанная из хранилища логов.
public struct StoredLogRecord: Sendable, Equatable {
    public var timestamp: Date
    public var source: LogSource
    /// Байты текста: строка wireproxy хранится без изменения байтов.
    public var text: Data

    public init(timestamp: Date, source: LogSource, text: Data) {
        self.timestamp = timestamp
        self.source = source
        self.text = text
    }
}

/// Порт хранилища логов (R-14). Записи с источником `manager` хранилище
/// принимает только значением `DiagnosticMessage`: свободного текста от
/// приложения оно не получает (R-26).
public protocol LogStore: Sendable {
    /// Строка вывода wireproxy в том виде, в каком получена.
    func appendOutputLine(_ line: Data, receivedAt: Date)

    /// Собственное сообщение приложения; текст берётся из каталога.
    func appendMessage(_ message: DiagnosticMessage, createdAt: Date)

    /// Последние записи, не больше `limit`, от старых к новым.
    func latestRecords(limit: Int) -> [StoredLogRecord]
}
