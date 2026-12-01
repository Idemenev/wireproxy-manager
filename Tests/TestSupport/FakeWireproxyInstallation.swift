import Foundation

/// Копия заглушки `FakeWireproxy` во временном каталоге теста: у каждого теста
/// свой исполняемый файл, свой файл управления и свой журнал.
public struct FakeWireproxyInstallation: Sendable {
    /// Запись журнала заглушки: один вызов.
    public struct JournalEntry: Decodable, Sendable {
        public var time: Double
        public var pid: Int32
        public var mode: String
        public var arguments: [String]
        public var environment: [String: String]
        public var inputSHA256: String
        public var inputBytes: Int
    }

    public struct MissingProduct: Error {}

    public let directory: TemporaryDirectory
    public var executableURL: URL { directory.url.appendingPathComponent("FakeWireproxy") }

    public init() throws {
        directory = try TemporaryDirectory(prefix: "wpm-fake")
        try FileManager.default.copyItem(at: try Self.builtProductURL(named: "FakeWireproxy"), to: executableURL)
    }

    /// Исполняемый файл цели пакета из каталога сборки. Каталог находится по
    /// расположению загруженного кода тестов: продукты лежат выше него.
    public static func builtProductURL(named name: String) throws -> URL {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let imagePath = info.dli_fname else { throw MissingProduct() }
        var url = URL(fileURLWithPath: String(cString: imagePath))
        for _ in 0..<5 {
            url.deleteLastPathComponent()
            let candidate = url.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), !isDirectory.boolValue,
                FileManager.default.isExecutableFile(atPath: candidate.path)
            {
                return candidate
            }
        }
        throw MissingProduct()
    }

    /// Задаёт поведение заглушки: содержимое файла управления в JSON.
    public func writeControl(_ json: String) throws {
        try Data(json.utf8).write(to: directory.url.appendingPathComponent("fake-wireproxy.control.json"))
    }

    public func journal() throws -> [JournalEntry] {
        let url = directory.url.appendingPathComponent("fake-wireproxy.journal.jsonl")
        guard let data = try? Data(contentsOf: url) else { return [] }
        return try data.split(separator: 0x0A).map { try JSONDecoder().decode(JournalEntry.self, from: Data($0)) }
    }

    /// Ждёт, пока в журнале не появится `count` записей.
    public func waitForJournal(count: Int, timeout: TimeInterval = 5) throws -> [JournalEntry] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let entries = try journal()
            if entries.count >= count { return entries }
            usleep(5000)
        }
        return try journal()
    }
}
