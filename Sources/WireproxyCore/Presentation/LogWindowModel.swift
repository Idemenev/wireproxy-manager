import Foundation

/// Модель окна логов (contracts/ui.md, «Окно логов»; FR-034, FR-054, FR-070,
/// FR-036). Существует, только пока окно открыто (data-model.md, «Буфер окна
/// логов»): последние 500 записей и строка состояния отдельно от списка.
public struct LogWindowModel: Sendable, Equatable {
    public static let limit = 500
    /// Строка о хранилище (FR-036): при ней записей нет и строки FR-070 нет.
    public static let storageUnavailableLine = "Logs unavailable: log storage could not be secured."
    /// Строка FR-070: процесс взят под управление после сбоя приложения.
    public static let outputUnavailableLine = "Wireproxy logs unavailable until process restart."

    public let storage: LogStoreState
    public private(set) var records: [StoredLogRecord] = []
    private var isOutputUnavailable = false

    /// `records` — последние записи хранилища; при недоступном хранилище не показываются.
    public init(storage: LogStoreState, records: [StoredLogRecord], status: SupervisorStatus) {
        self.storage = storage
        guard storage == .available else { return }
        self.records = Array(records.suffix(Self.limit))
        update(status)
    }

    /// Строка состояния окна: о хранилище, иначе FR-070, иначе нет.
    public var statusLine: String? {
        if storage == .unavailable { return Self.storageUnavailableLine }
        return isOutputUnavailable ? Self.outputUnavailableLine : nil
    }

    /// Новая сохранённая запись, пока окно открыто; самая старая уходит сверх 500.
    public mutating func append(_ record: StoredLogRecord) {
        guard storage == .available else { return }
        records.append(record)
        if records.count > Self.limit { records.removeFirst(records.count - Self.limit) }
    }

    /// Записи заново из хранилища: прежние сегменты удалены ради предела
    /// хранения, и их записи больше не показываются (FR-035 важнее FR-034).
    public mutating func replaceRecords(_ latest: [StoredLogRecord]) {
        guard storage == .available else { return }
        records = Array(latest.suffix(Self.limit))
    }

    /// Текущий процесс: строка FR-070 видна, пока он взят под управление после сбоя.
    public mutating func update(_ status: SupervisorStatus) {
        isOutputUnavailable = storage == .available && status.managed?.output == .unavailableUntilRestart
    }

    /// Строка записи: местное время до секунды, источник, текст. Неверные
    /// последовательности UTF-8 показываются знаком подстановки (FR-054).
    public static func line(_ record: StoredLogRecord, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: record.timestamp)
        let time = String(
            format: "%04d-%02d-%02d %02d:%02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0,
            parts.second ?? 0)
        let source = record.source.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)
        return "\(time)  \(source)  \(String(decoding: record.text, as: UTF8.self))"
    }
}
