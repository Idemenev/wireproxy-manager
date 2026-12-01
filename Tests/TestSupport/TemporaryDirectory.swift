import Foundation

/// Временный каталог теста в системном расположении временных файлов;
/// удаляется вместе с объектом. В рабочее дерево репозитория тесты не пишут.
public final class TemporaryDirectory: Sendable {
    public let url: URL

    public init(prefix: String = "wpm-test") throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    /// Биты доступа объекта файловой системы.
    public static func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}
