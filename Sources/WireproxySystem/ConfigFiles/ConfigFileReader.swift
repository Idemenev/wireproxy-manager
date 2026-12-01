import Foundation
import WireproxyCore

/// Чтение файла конфигурации по дескриптору (R-05): все проверки относятся к
/// файлу, который фактически открыт, и содержимое читается из того же
/// дескриптора. Файл открывается только на чтение и не изменяется (FR-005).
public struct SystemConfigFileReader: ConfigFileReader {
    /// Наибольший размер файла конфигурации: 1 МиБ.
    public static let sizeLimit = 1 << 20
    /// Сколько раз читается файл, который меняется во время чтения.
    private static let attempts = 3

    private let afterRead: (@Sendable () -> Void)?

    /// `afterRead` вызывается после чтения содержимого и до повторного снятия
    /// сведений о файле: тесты изображают им изменение файла во время чтения.
    public init(afterRead: (@Sendable () -> Void)? = nil) {
        self.afterRead = afterRead
    }

    public func read(path: String) -> Result<ConfigFileContent, ConfigFileFailure> {
        // Без ожидания: именованный канал по пути конфигурации не останавливает
        // приложение. Символическая ссылка проходится: проверяется её цель (FR-018).
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .failure(.missingOrUnreadable) }
        defer { close(descriptor) }

        for _ in 0..<Self.attempts {
            var before = stat()
            guard fstat(descriptor, &before) == 0 else { return .failure(.missingOrUnreadable) }
            guard before.st_mode & S_IFMT == S_IFREG else { return .failure(.notRegularFile) }
            if let failure = Self.accessFailure(descriptor, before) { return .failure(failure) }
            guard before.st_size <= Self.sizeLimit else { return .failure(.tooLarge) }

            guard let data = Self.readAll(descriptor) else { return .failure(.missingOrUnreadable) }
            guard data.count <= Self.sizeLimit else { return .failure(.tooLarge) }
            afterRead?()

            // Сведения сняты до и после чтения: если они разошлись, файл менялся.
            var after = stat()
            guard fstat(descriptor, &after) == 0 else { return .failure(.missingOrUnreadable) }
            // Владелец, права и список доступа могли измениться, пока файл
            // читался: время изменения содержимого при этом остаётся прежним.
            if let failure = Self.accessFailure(descriptor, after) { return .failure(failure) }
            let unchanged =
                before.st_dev == after.st_dev && before.st_ino == after.st_ino && before.st_size == after.st_size
                && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
                && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec && Int64(data.count) == after.st_size
            if unchanged {
                return .success(
                    ConfigFileContent(path: path, device: UInt64(after.st_dev), inode: UInt64(after.st_ino), data: data))
            }
        }
        return .failure(.changedWhileReading)
    }

    /// Проверки владельца, прав доступа и списка доступа по открытому дескриптору.
    private static func accessFailure(_ descriptor: Int32, _ status: stat) -> ConfigFileFailure? {
        guard status.st_uid == getuid() else { return .foreignOwner }
        guard status.st_mode & 0o077 == 0 else { return .accessibleByGroupOrOthers }
        guard !hasACL(descriptor) else { return .hasACL }
        return nil
    }

    /// Есть ли у файла расширенный список доступа. Если это выяснить не
    /// удалось, безопасность подтвердить нельзя: ответ — «есть».
    private static func hasACL(_ descriptor: Int32) -> Bool {
        guard let list = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return errno != ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        var entry: acl_entry_t?
        return acl_get_entry(list, ACL_FIRST_ENTRY.rawValue, &entry) == 0
    }

    /// Читает файл с начала, не больше предела и ещё одного байта.
    private static func readAll(_ descriptor: Int32) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while data.count <= sizeLimit {
            let count = pread(descriptor, &buffer, buffer.count, off_t(data.count))
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
