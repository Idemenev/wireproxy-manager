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

    /// Канонический путь исполняемого файла, как его сообщает система для процесса.
    /// `URL.resolvingSymlinksInPath` не годится: он убирает начало `/private`.
    public var canonicalExecutablePath: String {
        guard let resolved = realpath(executableURL.path, nil) else { return executableURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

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

    /// Запускает заглушку дочерним процессом теста с явным окружением;
    /// конфигурация передаётся через stdin.
    public func launch(
        arguments: [String] = ["-c", "/dev/stdin"], environment: [String: String] = [:], input: Data = Data()
    ) throws -> Process {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        stdin.fileHandleForWriting.write(input)
        try stdin.fileHandleForWriting.close()
        return process
    }

    /// Запускает заглушку так, что её родителем становится PID 1: через
    /// оболочку, которая сразу завершается. Возвращает PID заглушки.
    public func launchDetached(environment: [String: String] = [:]) throws -> Int32 {
        let known = try journal().count
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", #""$0" -c /dev/stdin </dev/null >/dev/null 2>&1 &"#, executableURL.path]
        shell.environment = environment
        try shell.run()
        shell.waitUntilExit()
        guard let entry = try waitForJournal(count: known + 1).last, try journal().count > known else {
            throw MissingProduct()
        }
        return entry.pid
    }

    /// Есть ли процесс с таким PID; зомби процессом не считается.
    public static func processExists(_ pid: Int32) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status != 5
    }

    /// Завершает процесс заглушки и ждёт, пока он исчезнет.
    public static func terminate(pid: Int32) {
        kill(pid, SIGKILL)
        let deadline = Date().addingTimeInterval(5)
        while processExists(pid), Date() < deadline { usleep(5000) }
    }
}
