import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Вердикт `Scripts/check-manager-records.sh` (quickstart.md, «Проверка
/// обращения с секретами и логами на рабочей конфигурации»): записи с
/// источником `manager` сверяются с формами каталога сообщений, их
/// содержимое не печатается; аргументы работающего процесса — только
/// `-c /dev/stdin`. Сегменты пишутся тем же кодированием, что и в
/// приложении, во временный каталог; сигналов скрипт не отправляет.
@Suite struct ManagerRecordsScriptTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let success = "all manager records match the catalogue"

    struct Outcome {
        var exitCode: Int32
        var output: String
    }

    /// Каталог приложения с сегментами из этих строк.
    static func appDirectory(_ segments: [Data]) throws -> TemporaryDirectory {
        let directory = try TemporaryDirectory(prefix: "wpm-records")
        let logs = directory.url.appendingPathComponent("Logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for (index, segment) in segments.enumerated() {
            try segment.write(to: logs.appendingPathComponent("log-\(index + 1).jsonl"))
        }
        return directory
    }

    static func line(_ text: String, _ source: LogSource = .manager) -> Data {
        LogRecord(timestamp: Date(timeIntervalSince1970: 1_796_299_588.512), source: source, text: Data(text.utf8)).encodedLine()
    }

    static func check(_ directory: URL) throws -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [root.appendingPathComponent("Scripts/check-manager-records.sh").path, "--app-dir", directory.path]
        process.environment = ["PATH": "/usr/bin:/bin", "WPM_MEASURE": try FakeWireproxyInstallation.builtProductURL(named: "wpm-measure").path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Outcome(exitCode: process.terminationStatus, output: String(decoding: output, as: UTF8.self))
    }

    /// Каждое сообщение каталога — с полями и без — признаётся.
    @Test func everyMessageOfTheCatalogueMatches() throws {
        var texts = try DiagnosticMessageTests.samples().map(\.text)
        // Все виды отказа конфигурации, все секции и ключи.
        texts += ConfigRefusalKind.allCases.map { MessageCatalogue.text(for: .configurationRefused(kind: $0, details: nil)) }
        let config = try DiagnosticMessageTests.path("/Users/tester/My Configs/proxy (1).ini")
        for section in ConfigSection.allCases {
            for key in ConfigKey.allCases {
                let details = ConfigRefusalDetails(file: config, section: section, key: key, endpoint: nil)
                texts.append(MessageCatalogue.text(for: .configurationRefused(kind: .unsupportedKey, details: details)))
            }
        }
        // Запись приложения, заменённая сообщением о размере.
        texts.append(LineAssembler.omittedText)
        let lines = texts.map { Self.line($0) } + [Self.line("wireproxy output is not checked: password=x", .wireproxy)]
        let directory = try Self.appDirectory([lines.prefix(30).reduce(Data(), +), lines.dropFirst(30).reduce(Data(), +)])

        let outcome = try Self.check(directory.url)
        #expect(outcome.exitCode == 0, "\(outcome.output)")
        #expect(outcome.output.contains(Self.success))
        #expect(outcome.output.contains("manager records: \(texts.count)"))
        #expect(outcome.output.contains("process arguments: no running instance"))
    }

    @Test(arguments: [
        "password=wpm-test-secret-7f3a",
        "Launch failed: wpm-test-secret-7f3a",
        "Connection failed. Error: POSIX 61 (Connection refused).",
        "HTTP proxy 127.0.0.1:8088: Connection failed. Check target: www.gstatic.com:443. Error: POSIX sixty-one.",
        "Configuration refused: quoted value. Password: wpm-test-secret-7f3a.",
        "Configuration validated\\u0000",
    ])
    func aRecordOutsideTheCatalogueIsReportedWithoutItsText(text: String) throws {
        let directory = try Self.appDirectory([Self.line("Configuration validated") + Self.line(text)])
        let outcome = try Self.check(directory.url)
        #expect(outcome.exitCode == 1)
        #expect(outcome.output.contains("manager records not matching the catalogue: 1 of 2"))
        #expect(!outcome.output.contains(Self.success))
        #expect(!outcome.output.contains("wpm-test-secret"))
        #expect(!outcome.output.contains("Connection refused"))
    }

    /// Регрессия ревью US3 (блокер 5): запись приложения с иным порядком полей
    /// не узнавалась как запись приложения и не проверялась.
    @Test func aManagerRecordWithAnotherOrderOfFieldsIsChecked() throws {
        let reordered = Data(#"{"s":"manager","t":"2026-12-03T12:00:00.000Z","m":"password=wpm-test-secret-7f3a"}"#.utf8 + [0x0A])
        let directory = try Self.appDirectory([Self.line("Configuration validated") + reordered])
        let outcome = try Self.check(directory.url)
        #expect(outcome.exitCode == 1)
        #expect(outcome.output.contains("manager records not matching the catalogue: 1 of 2"))
        #expect(!outcome.output.contains("wpm-test-secret"))
    }

    /// Регрессия ревью US3 (блокер 5): форма совпадала, а значение полей было недопустимым.
    /// Путь файла — поле свободного вида: текст после `File: /` им и считается.
    @Test(arguments: [
        "HTTP proxy 999.1.1.1:8088: Connection failed.",
        "HTTP proxy 127.0.0.1:99999: Connection failed.",
        "HTTP proxy 127.0.0.1:8088: Connection failed. Error: SECRET 61.",
        "HTTP proxy 127.0.0.1:8088: Connection failed. Check target: secret_value.example:443.",
        "Configuration refused: secret value.",
        "Proxy address unavailable: 127.0.0.1:8088, secret:1080",
        "Process exited with code 99999999999.",
    ])
    func aRecordWithAValueOutsideTheCatalogueIsNotAMatch(text: String) throws {
        let directory = try Self.appDirectory([Self.line(text)])
        let outcome = try Self.check(directory.url)
        #expect(outcome.exitCode == 1, "\(outcome.output)")
        #expect(outcome.output.contains("manager records not matching the catalogue: 1 of 1"))
    }

    /// Регрессия ревью US3 (блокер 5): строка, источник которой не установить,
    /// пропускалась, и итог был успешным.
    @Test func aLineWhoseSourceIsUnknownIsNotASuccess() throws {
        let unknown = Data(#"{"t":"2026-12-03T12:00:00.000Z","m":"password=wpm-test-secret-7f3a"}"#.utf8 + [0x0A])
        let directory = try Self.appDirectory([Self.line("Configuration validated") + unknown])
        let outcome = try Self.check(directory.url)
        #expect(outcome.exitCode == 1)
        #expect(outcome.output.contains("lines that cannot be read: 1"))
        #expect(!outcome.output.contains("wpm-test-secret"))
        // Регрессия целевого ревью US3 №5: сообщение об успехе — только при успехе.
        #expect(!outcome.output.contains(Self.success))
    }

    /// Регрессия целевого ревью US3 №5: без записей приложения сверять нечего —
    /// итог не засчитывается, сообщения об успехе нет.
    @Test func withoutManagerRecordsTheResultIsNotCounted() throws {
        let directory = try Self.appDirectory([Self.line("peer - Sending handshake initiation", .wireproxy)])
        let outcome = try Self.check(directory.url)
        #expect(outcome.exitCode == 2)
        #expect(outcome.output.contains("manager records: 0"))
        #expect(outcome.output.contains("not counted"))
        #expect(!outcome.output.contains(Self.success))
    }

    /// Регрессия целевого ревью US3 №5: повторный ключ делает строку
    /// неоднозначной — разные разборщики видят разный источник и текст.
    @Test(arguments: [
        #"{"t":"2026-12-03T12:00:00.000Z","s":"manager","m":"password=wpm-test-secret-7f3a","s":"wireproxy"}"#,
        #"{"t":"2026-12-03T12:00:00.000Z","s":"wireproxy","s":"manager","m":"password=wpm-test-secret-7f3a"}"#,
        #"{"t":"2026-12-03T12:00:00.000Z","s":"manager","m":"password=wpm-test-secret-7f3a","m":"Configuration validated"}"#,
    ])
    func aLineWithARepeatedKeyIsNotASuccess(line: String) throws {
        let directory = try Self.appDirectory([Self.line("Configuration validated") + Data(line.utf8 + [0x0A])])
        let outcome = try Self.check(directory.url)
        #expect(outcome.exitCode == 1, "\(outcome.output)")
        #expect(!outcome.output.contains(Self.success))
        #expect(!outcome.output.contains("wpm-test-secret"))
    }

    @Test func aDamagedManagerLineIsNotAMatch() throws {
        let damaged = Data(#"{"t":"2026-12-03T12:00:00.000Z","s":"manager","x":"cGFzc3dvcmQ="}"#.utf8 + [0x0A])
            + Data(#"{"t":"2026-12-03T12:00:00.000Z","s":"manager","m":"Configuration valid"#.utf8)
        let directory = try Self.appDirectory([Self.line("Stop failed") + damaged])
        let outcome = try Self.check(directory.url)
        #expect(outcome.exitCode == 1)
        // Запись с полем `x` — запись приложения не той формы; оборванная строка не читается.
        #expect(outcome.output.contains("manager records not matching the catalogue: 1 of 2"))
        #expect(outcome.output.contains("lines that cannot be read: 1"))
    }

    @Test func missingLogsAreNotASuccess() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-records")
        let outcome = try Self.check(directory.url)
        #expect(outcome.exitCode == 2)
        #expect(!outcome.output.contains(Self.success))
    }
}
