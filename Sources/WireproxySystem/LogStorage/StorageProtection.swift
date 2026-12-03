import Darwin
import Foundation
import WireproxyCore

/// Защита хранилища логов (FR-036, R-14; contracts/storage.md): каталог
/// `Logs/` — 0700, сегменты — 0600, владелец — текущий пользователь,
/// расширенных списков доступа нет. Сведения берутся по дескриптору открытого
/// объекта (как для файлов конфигурации, R-05); несоответствие битов и списка
/// устраняется. Если подтвердить или восстановить права не удалось, хранилище
/// недоступно, и сегменты после отказа не трогаются.
public enum StorageProtection {
    static let directoryMode: mode_t = 0o700
    static let segmentMode: mode_t = 0o600

    /// Сегмент на диске: имя, под которым он найден, номер из имени
    /// `log-<номер>.jsonl` и размер в байтах. Файл открывается по найденному
    /// имени: `log-01.jsonl` и `log-1.jsonl` — разные файлы.
    struct Segment: Equatable {
        var name: String
        var number: Int
        var size: Int
    }

    /// Проверенный каталог: открытый дескриптор и его сегменты по возрастанию номера.
    struct Secured {
        var directory: Int32
        var segments: [Segment]
    }

    /// Проверяет и исправляет каталог `Logs/` и все его сегменты; создаёт каталог, если его нет.
    public static func secure(_ logs: URL) -> LogStoreState {
        guard let secured = open(logs) else { return .unavailable }
        close(secured.directory)
        return .available
    }

    /// Создаёт при необходимости и проверяет каталог и сегменты; `nil` — хранилище недоступно.
    /// Дескриптор каталога остаётся открытым: новые сегменты создаются относительно него.
    static func open(_ logs: URL) -> Secured? {
        if mkdir(logs.path, directoryMode) != 0, errno != EEXIST { return nil }
        // Символическая ссылка вместо каталога не открывается.
        let directory = Darwin.open(logs.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        guard secure(descriptor: directory, mode: directoryMode, type: S_IFDIR), let found = segmentNames(directory) else {
            close(directory)
            return nil
        }
        var segments: [Segment] = []
        for (name, number) in found.sorted(by: { ($0.number, $0.name) < ($1.number, $1.name) }) {
            let file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            var status = stat()
            let secured = file >= 0 && secure(descriptor: file, mode: segmentMode, type: S_IFREG) && fstat(file, &status) == 0
            if file >= 0 { close(file) }
            guard secured else {
                close(directory)
                return nil
            }
            segments.append(Segment(name: name, number: number, size: Int(status.st_size)))
        }
        return Secured(directory: directory, segments: segments)
    }

    /// Проверяет и исправляет один открытый объект: тип, владелец, биты доступа,
    /// отсутствие расширенного списка доступа. После исправления — повторная проверка.
    static func secure(descriptor: Int32, mode: mode_t, type: mode_t = S_IFREG) -> Bool {
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == type, status.st_uid == getuid() else { return false }
        if status.st_mode & 0o7777 != mode, fchmod(descriptor, mode) != 0 { return false }
        if SystemConfigFileReader.hasACL(descriptor) {
            guard let empty = acl_init(0) else { return false }
            defer { acl_free(UnsafeMutableRawPointer(empty)) }
            guard acl_set_fd_np(descriptor, empty, ACL_TYPE_EXTENDED) == 0 else { return false }
        }
        guard fstat(descriptor, &status) == 0 else { return false }
        return status.st_mode & 0o7777 == mode && !SystemConfigFileReader.hasACL(descriptor)
    }

    static func name(_ number: Int) -> String { "log-\(number).jsonl" }

    /// Номер сегмента из имени файла; прочие файлы каталога сегментами не считаются.
    static func number(_ name: String) -> Int? {
        guard name.hasPrefix("log-"), name.hasSuffix(".jsonl") else { return nil }
        let digits = name.dropFirst(4).dropLast(6)
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber), let number = Int(digits), number > 0
        else { return nil }
        return number
    }

    /// Имена и номера сегментов в открытом каталоге; `nil` — каталог прочитать не удалось.
    private static func segmentNames(_ directory: Int32) -> [(name: String, number: Int)]? {
        let copy = dup(directory)
        guard copy >= 0 else { return nil }
        guard let stream = fdopendir(copy) else {
            close(copy)
            return nil
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var found: [(name: String, number: Int)] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            if let number = number(name) { found.append((name, number)) }
        }
        return found
    }
}
