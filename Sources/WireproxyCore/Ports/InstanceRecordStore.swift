import Foundation

/// Итог чтения записи экземпляра (R-08). Файл, который не читается, — не
/// отсутствие записи.
public enum InstanceRecordReadResult: Sendable, Equatable {
    /// Сохранённая запись, прошедшая разбор.
    case record(InstanceRecord)
    /// Система подтвердила, что файла нет.
    case absent
    /// Файл есть, но не читается, не разбирается либо содержит недопустимые значения.
    case unavailable
}

/// Запись экземпляра не удалось сохранить или удалить.
public struct InstanceRecordStoreFailure: Error, Sendable, Equatable {
    public var systemErrorCode: Int32?

    public init(systemErrorCode: Int32?) {
        self.systemErrorCode = systemErrorCode
    }
}

/// Порт хранилища записи экземпляра `instance.json` (R-08, contracts/storage.md).
public protocol InstanceRecordStore: Sendable {
    func read() -> InstanceRecordReadResult

    /// Атомарное сохранение: временный файл, сброс на диск, переименование, сброс каталога.
    func save(_ record: InstanceRecord) throws(InstanceRecordStoreFailure)

    func remove() throws(InstanceRecordStoreFailure)
}
