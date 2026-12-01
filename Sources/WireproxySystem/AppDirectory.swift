import Foundation

/// Операция с каталогом приложения не удалась. Из системной ошибки остаётся только код (R-26).
public struct AppDirectoryFailure: Error, Sendable, Equatable {
    public var systemErrorCode: Int32

    public init(systemErrorCode: Int32) {
        self.systemErrorCode = systemErrorCode
    }
}

/// Каталог приложения (contracts/storage.md): режим каталога 0700, файлов —
/// 0600; режимы задаются явно. Расположение передаётся параметром (R-14),
/// поэтому тесты работают во временном каталоге.
public struct AppDirectory: Sendable, Equatable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `~/Library/Application Support/WireproxyManager`.
    public static func defaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/WireproxyManager", isDirectory: true)
    }

    /// Файл блокировки единственного экземпляра.
    public var lockFileURL: URL { url.appendingPathComponent("instance.lock") }

    /// Запись экземпляра.
    public var instanceRecordURL: URL { url.appendingPathComponent("instance.json") }

    /// Каталог сегментов логов.
    public var logsURL: URL { url.appendingPathComponent("Logs", isDirectory: true) }

    /// Создаёт каталог приложения с режимом 0700; существующему каталогу задаёт этот режим.
    public func prepare() throws(AppDirectoryFailure) {
        // Каталоги пути создаются по одному: существующие остаются как есть.
        var path = ""
        for component in url.pathComponents where component != "/" {
            path += "/" + component
            if mkdir(path, 0o700) != 0, errno != EEXIST {
                throw AppDirectoryFailure(systemErrorCode: errno)
            }
        }
        // Режим задаётся по дескриптору: путь, занятый не каталогом, даёт ошибку.
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw AppDirectoryFailure(systemErrorCode: errno)
        }
        defer { close(descriptor) }
        if fchmod(descriptor, 0o700) != 0 {
            throw AppDirectoryFailure(systemErrorCode: errno)
        }
    }

    /// Открывает файл каталога на чтение и запись, создавая его при отсутствии,
    /// и задаёт режим 0600. Дескриптор закрывает вызывающая сторона.
    /// По символической ссылке переход не выполняется: ссылка на месте файла —
    /// ошибка `ELOOP`, а файл, на который она указывает, не создаётся и не меняется.
    public func openFile(named name: String) -> Result<Int32, AppDirectoryFailure> {
        let descriptor = open(url.appendingPathComponent(name).path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            return .failure(AppDirectoryFailure(systemErrorCode: errno))
        }
        if fchmod(descriptor, 0o600) != 0 {
            let code = errno
            close(descriptor)
            return .failure(AppDirectoryFailure(systemErrorCode: code))
        }
        return .success(descriptor)
    }
}
