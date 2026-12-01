import Foundation
import WireproxyCore

/// Хранилище записи экземпляра в файле `instance.json` каталога приложения
/// (R-08, contracts/storage.md).
public final class InstanceRecordFileStore: InstanceRecordStore {
    /// Запись заведомо меньше; файл больше считается недопустимым.
    private static let sizeLimit = 1 << 20

    private let directory: AppDirectory

    public init(directory: AppDirectory) {
        self.directory = directory
    }

    /// «Записи нет» — только если система подтвердила отсутствие файла. Любая
    /// другая ошибка и любая неразобранная запись — «сведения недоступны»;
    /// файл при этом не изменяется и не удаляется. По символической ссылке
    /// переход не выполняется: ссылка на месте записи — «сведения недоступны».
    public func read() -> InstanceRecordReadResult {
        let descriptor = open(directory.instanceRecordURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            return errno == ENOENT ? .absent : .unavailable
        }
        defer { close(descriptor) }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                return .unavailable
            }
            if count == 0 { break }
            data.append(buffer, count: count)
            if data.count > Self.sizeLimit { return .unavailable }
        }
        return InstanceRecord.decoded(from: data).map(InstanceRecordReadResult.record) ?? .unavailable
    }

    /// Атомарное сохранение: временный файл в том же каталоге, сброс на диск,
    /// переименование, сброс каталога. Читатель видит прежнюю либо новую запись целиком.
    /// Ошибка любого шага, включая открытие и сброс каталога, — отказ сохранения.
    public func save(_ record: InstanceRecord) throws(InstanceRecordStoreFailure) {
        let finalPath = directory.instanceRecordURL.path
        let temporaryPath = finalPath + ".tmp"
        // По символической ссылке переход не выполняется: ссылка на месте
        // временного файла — отказ сохранения, её цель не создаётся и не меняется.
        let descriptor = open(temporaryPath, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw InstanceRecordStoreFailure(systemErrorCode: errno) }

        var failure: Int32?
        if fchmod(descriptor, 0o600) != 0 { failure = errno }
        if failure == nil { failure = Self.writeAll(record.encoded(), to: descriptor) }
        if failure == nil, fcntl(descriptor, F_FULLFSYNC) != 0, fsync(descriptor) != 0 { failure = errno }
        close(descriptor)
        if failure == nil, rename(temporaryPath, finalPath) != 0 { failure = errno }
        if let failure {
            unlink(temporaryPath)
            throw InstanceRecordStoreFailure(systemErrorCode: failure)
        }

        // Сброс каталога: переименование переживает отказ питания. Без него
        // сохранение не подтверждено, хотя файл уже может быть на месте.
        let directoryDescriptor = open(directory.url.path, O_RDONLY | O_CLOEXEC)
        guard directoryDescriptor >= 0 else { throw InstanceRecordStoreFailure(systemErrorCode: errno) }
        let syncFailure: Int32? = fsync(directoryDescriptor) == 0 ? nil : errno
        close(directoryDescriptor)
        if let syncFailure { throw InstanceRecordStoreFailure(systemErrorCode: syncFailure) }
    }

    public func remove() throws(InstanceRecordStoreFailure) {
        if unlink(directory.instanceRecordURL.path) != 0, errno != ENOENT {
            throw InstanceRecordStoreFailure(systemErrorCode: errno)
        }
    }

    /// Записывает все байты; возвращает код ошибки либо `nil`.
    private static func writeAll(_ data: Data, to descriptor: Int32) -> Int32? {
        data.withUnsafeBytes { buffer -> Int32? in
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return errno
                }
                offset += written
            }
            return nil
        }
    }
}
