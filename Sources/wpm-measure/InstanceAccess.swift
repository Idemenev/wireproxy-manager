import Darwin
import Foundation
import WireproxyCore

/// Запись экземпляра для замеров (P1.1, R-08): каталог приложения и файл
/// записи проверяются и читаются через одни и те же дескрипторы, поэтому
/// проверенный объект — тот же, что прочитан (TOCTOU исключён). Каталог
/// открыт только на чтение; его дескриптор — он же блокировка измерителя.
package enum InstanceAccess {
    /// Сведения об объекте файловой системы, нужные проверке.
    package struct Metadata: Sendable, Equatable {
        package var isDirectory: Bool
        package var isRegularFile: Bool
        package var owner: UInt32
        /// Биты доступа без типа объекта.
        package var mode: UInt16
        package var links: UInt16
        package var hasExtendedACL: Bool

        package init(isDirectory: Bool, isRegularFile: Bool, owner: UInt32, mode: UInt16, links: UInt16, hasExtendedACL: Bool) {
            self.isDirectory = isDirectory
            self.isRegularFile = isRegularFile
            self.owner = owner
            self.mode = mode
            self.links = links
            self.hasExtendedACL = hasExtendedACL
        }
    }

    /// Нарушение защиты каталога приложения: владелец — этот пользователь,
    /// режим 0700, расширенного списка доступа нет (contracts/storage.md).
    package static func directoryDefect(_ metadata: Metadata, user: UInt32) -> String? {
        guard metadata.isDirectory else { return "the application directory is not a directory" }
        guard metadata.owner == user else { return "the application directory belongs to another user" }
        guard metadata.mode == 0o700 else { return "the application directory is not 0700" }
        guard !metadata.hasExtendedACL else { return "the application directory has an access control list" }
        return nil
    }

    /// Нарушение защиты файла записи: обычный файл этого пользователя, режим
    /// 0600, одна жёсткая ссылка, расширенного списка доступа нет.
    package static func recordDefect(_ metadata: Metadata, user: UInt32) -> String? {
        guard metadata.isRegularFile else { return "the instance record is not a regular file" }
        guard metadata.owner == user else { return "the instance record belongs to another user" }
        guard metadata.mode == 0o600 else { return "the instance record is not 0600" }
        guard metadata.links == 1 else { return "the instance record has more than one hard link" }
        guard !metadata.hasExtendedACL else { return "the instance record has an access control list" }
        return nil
    }

    package struct Opened {
        /// Дескриптор каталога приложения: на нём держится блокировка измерителя.
        package var directory: Int32
        package var record: InstanceRecord
    }

    /// Предел размера записи — как у хранилища приложения.
    static let sizeLimit = 1 << 20

    /// Открывает каталог и запись; при отказе дескрипторов не остаётся.
    package static func open(_ url: URL) -> Result<Opened, Refusal> {
        let directory = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return .failure(Refusal("the application directory cannot be opened (errno \(errno))")) }
        let user = getuid()
        guard let directoryInfo = metadata(of: directory) else {
            close(directory)
            return .failure(Refusal("the application directory cannot be examined"))
        }
        if let defect = directoryDefect(directoryInfo, user: user) {
            close(directory)
            return .failure(Refusal(defect))
        }
        // Без ожидания: FIFO на месте записи не задерживает открытие; тип
        // проверяется по тому же дескриптору ниже (`recordDefect`).
        let file = openat(directory, "instance.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else {
            let code = errno
            close(directory)
            return .failure(Refusal(code == ELOOP ? "the instance record is a symbolic link" : "the instance record cannot be opened (errno \(code))"))
        }
        defer { close(file) }
        guard let fileInfo = metadata(of: file) else {
            close(directory)
            return .failure(Refusal("the instance record cannot be examined"))
        }
        if let defect = recordDefect(fileInfo, user: user) {
            close(directory)
            return .failure(Refusal(defect))
        }
        // Читается тот же открытый файл, что проверен.
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = read(file, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else {
                close(directory)
                return .failure(Refusal("the instance record cannot be read"))
            }
            if count == 0 { break }
            data.append(buffer, count: count)
            guard data.count <= sizeLimit else {
                close(directory)
                return .failure(Refusal("the instance record is too large"))
            }
        }
        guard let record = InstanceRecord.decoded(from: data), record.state == .running, record.pid != nil else {
            close(directory)
            return .failure(Refusal("the instance record is not a record of a running process"))
        }
        return .success(Opened(directory: directory, record: record))
    }

    package struct Refusal: Error, Equatable {
        package var reason: String
        init(_ reason: String) { self.reason = reason }
    }

    static func metadata(of descriptor: Int32) -> Metadata? {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        let type = info.st_mode & S_IFMT
        return Metadata(
            isDirectory: type == S_IFDIR, isRegularFile: type == S_IFREG, owner: info.st_uid, mode: UInt16(info.st_mode & 0o7777),
            links: UInt16(info.st_nlink), hasExtendedACL: hasExtendedACL(descriptor))
    }

    /// Есть ли у объекта хотя бы одна запись расширенного списка доступа.
    static func hasExtendedACL(_ descriptor: Int32) -> Bool {
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return false }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        return acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == 0
    }
}
