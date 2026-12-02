import Foundation

/// Изоляция явно выделенной тестовой сборки приложения (`WPM_TEST_BUILD`).
///
/// Тестовая сборка работает только в отдельном временном каталоге. Проверка
/// только читает сведения о файлах; обычная сборка приложения этот код не вызывает.
public enum TestBuildIsolation {
    /// Почему каталог не годится как каталог приложения тестовой сборки.
    public enum Failure: Error, Sendable, Equatable {
        /// Путь не задан.
        case notSet
        case notAbsolute
        /// Каталога нет либо по этому пути не каталог.
        case notADirectory
        case notOwnedByUser
        /// Каталог вне расположений временных файлов либо сам является таким расположением.
        case notTemporary
        /// Каталог совпадает со штатным каталогом приложения, лежит в нём либо содержит его.
        case overlapsStandardDirectory
    }

    /// Проверяет каталог приложения для тестовой сборки и возвращает его
    /// канонический путь. Каталог должен существовать, принадлежать текущему
    /// пользователю и после разрешения символических ссылок лежать внутри
    /// одного из расположений временных файлов, не пересекаясь со штатным
    /// каталогом приложения.
    public static func appDirectory(
        path: String?, temporaryRoots: [String], standardDirectory: String
    ) -> Result<String, Failure> {
        guard let path, !path.isEmpty else { return .failure(.notSet) }
        guard path.hasPrefix("/") else { return .failure(.notAbsolute) }
        guard let canonical = SystemProcessInspector.canonicalPath(of: path) else { return .failure(.notADirectory) }
        var status = stat()
        guard lstat(canonical, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { return .failure(.notADirectory) }

        let standard = canonicalPathAllowingMissingTail(standardDirectory)
        if canonical == standard || isInside(canonical, standard) || isInside(standard, canonical) {
            return .failure(.overlapsStandardDirectory)
        }
        guard temporaryRoots.contains(where: { isInside(canonical, $0) }) else { return .failure(.notTemporary) }
        guard status.st_uid == getuid() else { return .failure(.notOwnedByUser) }
        return .success(canonical)
    }

    /// Расположения временных файлов системы в каноническом виде: `/tmp` и
    /// каталог временных файлов пользователя.
    public static func systemTemporaryRoots() -> [String] {
        ["/tmp", NSTemporaryDirectory()].compactMap(SystemProcessInspector.canonicalPath(of:))
    }

    /// Лежит ли `path` строго внутри каталога `directory`; пути канонические.
    private static func isInside(_ path: String, _ directory: String) -> Bool {
        path.hasPrefix(directory.hasSuffix("/") ? directory : directory + "/")
    }

    /// Канонический путь, в котором последних каталогов может ещё не быть:
    /// разрешается самая длинная существующая часть, остаток дописывается.
    private static func canonicalPathAllowingMissingTail(_ path: String) -> String {
        var existing = URL(fileURLWithPath: path)
        var tail: [String] = []
        while existing.path != "/" {
            if let canonical = SystemProcessInspector.canonicalPath(of: existing.path) {
                return ([canonical] + tail.reversed()).joined(separator: "/")
            }
            tail.append(existing.lastPathComponent)
            existing.deleteLastPathComponent()
        }
        return "/" + tail.reversed().joined(separator: "/")
    }
}
