import Darwin
import Foundation
import WireproxyCore
import WireproxySystem

/// Сверка записей приложения с каталогом сообщений и проверка аргументов
/// управляемого процесса (quickstart.md, «Проверка обращения с секретами и
/// логами на рабочей конфигурации»; R-26, FR-037).
///
///   wpm-measure records [--app-directory <каталог приложения>]
///
/// Только читает: сегменты `Logs/log-<номер>.jsonl` и запись экземпляра.
/// Содержимое записей и аргументы процесса не печатаются — только числа и итог.
///
/// Строка сегмента разбирается как JSON, порядок полей не важен. Запись с
/// источником `manager` засчитывается, только если в ней ровно поля `t`, `s`,
/// `m`, она читается хранилищем (`LogRecord.decode`) и её текст — это вывод
/// каталога (`MessageCatalogue`) для сообщения с допустимыми полями: текст
/// разбирается в `DiagnosticMessage`, выводится каталогом заново и должен
/// совпасть байт в байт. Строка, источник которой не установить, засчитанной
/// не считается.
///
/// Код завершения и итог: 0 и `all manager records match the catalogue` —
/// записи приложения есть и все совпали, нечитаемых строк нет, аргументы
/// `-c /dev/stdin` либо работающего экземпляра нет; 1 и `result: failed` —
/// иначе, в том числе если аргументы не подтверждены; 2 — логов нет, они не
/// читаются или записей приложения нет: итог не засчитан.
package enum ManagerRecords {
    package struct Report: Equatable {
        package var managerRecords = 0
        package var mismatched = 0
        package var unreadableLines = 0
    }

    package enum ArgumentsCheck: Equatable {
        /// Записи экземпляра нет: процесс не работает.
        case noInstance
        case expected
        case unexpected
        /// Запись есть, но процесс не подтверждён либо его аргументы не получены.
        case notVerified
    }

    static func run(_ arguments: [String]) -> Int32? {
        guard arguments.count == 1 || (arguments.count == 3 && arguments[1] == "--app-directory") else { return nil }
        let directory = value(of: "--app-directory", in: arguments).map { URL(fileURLWithPath: $0) } ?? AppDirectory.defaultURL()
        guard let report = scan(logs: directory.appendingPathComponent("Logs", isDirectory: true)) else {
            print("no readable log segments found")
            return 2
        }
        var failed = false
        print("manager records: \(report.managerRecords)")
        if report.mismatched > 0 {
            print("manager records not matching the catalogue: \(report.mismatched) of \(report.managerRecords)")
            failed = true
        }
        if report.unreadableLines > 0 {
            print("lines that cannot be read: \(report.unreadableLines)")
            failed = true
        }
        switch checkArguments(appDirectory: directory) {
        case .noInstance: print("process arguments: no running instance")
        case .expected: print("process arguments: -c /dev/stdin")
        case .unexpected:
            print("process arguments: unexpected")
            failed = true
        case .notVerified:
            print("process arguments: not verified")
            failed = true
        }
        if failed {
            print("result: failed")
            return 1
        }
        // Без записей приложения соответствие каталогу не доказано.
        guard report.managerRecords > 0 else {
            print("result: not counted, there are no manager records")
            return 2
        }
        print("all manager records match the catalogue")
        return 0
    }

    // MARK: - Записи

    /// Строки всех сегментов; `nil` — сегментов нет либо какой-то не читается.
    package static func scan(logs: URL) -> Report? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: logs.path) else { return nil }
        let segments = names.filter { $0.wholeMatch(of: #/log-[0-9]+\.jsonl/#) != nil }.sorted()
        guard !segments.isEmpty else { return nil }
        var report = Report()
        for name in segments {
            guard let data = FileManager.default.contents(atPath: logs.appendingPathComponent(name).path) else { return nil }
            for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
                switch classify(Data(line)) {
                case .wireproxy: break
                case .manager(let text):
                    report.managerRecords += 1
                    if !isCatalogueText(text) { report.mismatched += 1 }
                case .malformedManager:
                    report.managerRecords += 1
                    report.mismatched += 1
                case .unreadable:
                    report.unreadableLines += 1
                }
            }
        }
        return report
    }

    enum Line: Equatable {
        case wireproxy
        case manager(String)
        case malformedManager
        case unreadable
    }

    static func classify(_ line: Data) -> Line {
        guard line.count < LogRecord.limit, let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return .unreadable
        }
        // Строка засчитывается, только если она в той единственной форме, в какой
        // её пишет хранилище: повторный ключ, другой порядок полей или лишние
        // знаки делают её неоднозначной для разных разборщиков.
        let isCanonical = LogRecord.decode(line).map { canonical($0, time: object["t"] as? String) == line } ?? false
        switch object["s"] as? String {
        case LogSource.wireproxy.rawValue?:
            return isCanonical ? .wireproxy : .unreadable
        case LogSource.manager.rawValue?:
            guard isCanonical, Set(object.keys) == ["t", "s", "m"], let record = LogRecord.decode(line), record.source == .manager,
                let text = String(data: record.text, encoding: .utf8)
            else { return .malformedManager }
            return .manager(text)
        default:
            return .unreadable
        }
    }

    /// Строка, которую хранилище записало бы для этой записи, с временем как в
    /// исходной строке: время сверяется с исходным текстом, а не после пересчёта.
    static func canonical(_ record: StoredLogRecord, time: String?) -> Data? {
        guard let time else { return nil }
        let encoded = LogRecord(timestamp: record.timestamp, source: record.source, text: record.text).encodedLine().dropLast()
        let prefix = Data(#"{"t":""#.utf8)
        guard encoded.starts(with: prefix), let end = encoded[(encoded.startIndex + prefix.count)...].firstIndex(of: 0x22) else { return nil }
        return prefix + Data(time.utf8) + encoded[end...]
    }

    // MARK: - Каталог сообщений

    /// Текст — вывод каталога для сообщения с допустимыми полями.
    package static func isCatalogueText(_ text: String) -> Bool {
        if text == LineAssembler.omittedText { return true }
        return candidates(for: text).contains { MessageCatalogue.text(for: $0) == text }
    }

    static var address: Regex<(Substring, host: Substring, port: Substring)> { #/(?<host>\[[0-9A-Fa-f:.]+\]|[0-9.]+):(?<port>[0-9]+)/# }
    static var proxyPrefix: Regex<(Substring, kind: Substring, host: Substring, port: Substring)> { #/(?<kind>HTTP|SOCKS5) proxy (?<host>\[[0-9A-Fa-f:.]+\]|[0-9.]+):(?<port>[0-9]+): /# }

    /// Сообщения, которые могли дать этот текст; сверяются повторным выводом.
    static func candidates(for text: String) -> [DiagnosticMessage] {
        var result: [DiagnosticMessage] = [
            .stopFailed, .previousProcessUnverifiable, .configurationValidated, .outputBufferSmallerThanRequested,
            .launchFailed(nil), .processCrashed(nil), .singleInstanceCheckFailed(nil), .proxyCredentialsNotRecovered(nil),
            .proxyAddressUnavailable([]), .configurationRejected(nil), .configurationCheckTimedOut(configFile: nil),
            .configurationCheckNotStarted(nil),
        ]
        result += CheckFailureReason.allCases.map { .connectivityCheckFailed(reason: $0, details: nil) }
        result += ConfigRefusalKind.allCases.map { .configurationRefused(kind: $0, details: nil) }
        if let match = text.wholeMatch(of: #/Process exited with code (-?[0-9]+)\./#), let code = Int32(match.1) {
            result.append(.processCrashed(.exitCode(code)))
        }
        if let match = text.wholeMatch(of: #/Process terminated by signal (-?[0-9]+)\./#), let signal = Int32(match.1) {
            result.append(.processCrashed(.signal(signal)))
        }
        result += connectivityFailures(text) + fileMessages(text) + proxyMessages(text)
        return result
    }

    static func endpoint(host: Substring, port: Substring) -> SocketEndpoint? {
        let bare = host.hasPrefix("[") ? host.dropFirst().dropLast() : host
        guard let address = IPAddress(String(bare)), let number = UInt16(port) else { return nil }
        return SocketEndpoint(address: address, port: number)
    }

    static func proxy(_ text: Substring) -> (ProxyReference, Substring)? {
        guard let match = text.prefixMatch(of: proxyPrefix), let endpoint = endpoint(host: match.host, port: match.port) else { return nil }
        let kind: ProxyKind = match.kind == "HTTP" ? .http : .socks5
        return (ProxyReference(kind: kind, endpoint: endpoint), text[match.range.upperBound...])
    }

    /// Категория системной ошибки по её имени в каталоге.
    static func category(_ name: Substring) -> SystemErrorCategory? {
        let probe = FilePath("/")!
        return SystemErrorCategory.allCases.first { category in
            let text = MessageCatalogue.text(for: .launchFailed(LaunchFailureDetails(executable: probe, error: .init(category: category, code: 0))))
            return text.hasSuffix(" Error: \(name) 0.")
        }
    }

    static func error(_ name: Substring, _ code: Substring) -> SystemErrorInfo? {
        guard let category = category(name), let value = Int32(code) else { return nil }
        return SystemErrorInfo(category: category, code: value)
    }

    static func connectivityFailures(_ text: String) -> [DiagnosticMessage] {
        guard let (proxy, rest) = proxy(text[...]) else { return [] }
        var result: [DiagnosticMessage] = []
        let form = #/(?<reason>[A-Za-z ]+)\.(?: Check target: (?<host>[^ ]+):(?<port>[0-9]+)\.)?(?: Error: (?<category>[A-Za-z]+) (?<code>-?[0-9]+)\.)?/#
        guard let match = rest.wholeMatch(of: form) else { return [] }
        var target: CheckTarget?
        if let host = match.host, let port = match.port {
            guard let name = DomainName(String(host)), let number = UInt16(port) else { return [] }
            target = CheckTarget(host: name, port: number)
        }
        var failure: SystemErrorInfo?
        if let category = match.category, let code = match.code {
            guard let parsed = error(category, code) else { return [] }
            failure = parsed
        }
        for reason in CheckFailureReason.allCases where MessageCatalogue.text(for: reason) == match.reason {
            result.append(.connectivityCheckFailed(reason: reason, details: ConnectivityFailureDetails(proxy: proxy, target: target, error: failure)))
        }
        return result
    }

    static func proxyMessages(_ text: String) -> [DiagnosticMessage] {
        var result: [DiagnosticMessage] = []
        if let (proxy, _) = proxy(text[...]) { result.append(.proxyCredentialsNotRecovered(proxy)) }
        if let rest = text.wholeMatch(of: #/Proxy address unavailable: (.+)/#)?.1 {
            let endpoints = rest.split(separator: ", ", omittingEmptySubsequences: false).map { part -> SocketEndpoint? in
                guard let match = part.wholeMatch(of: address) else { return nil }
                return endpoint(host: match.host, port: match.port)
            }
            if !endpoints.isEmpty, endpoints.allSatisfy({ $0 != nil }) { result.append(.proxyAddressUnavailable(endpoints.compactMap { $0 })) }
        }
        return result
    }

    /// Сообщения с путём файла. Путь — поле свободного вида: каждое его
    /// возможное окончание перед служебными полями пробуется отдельно.
    static func fileMessages(_ text: String) -> [DiagnosticMessage] {
        guard let marker = text.firstRange(of: " File: /") else { return [] }
        let head = String(text[..<marker.lowerBound])
        let tail = text[text.index(marker.upperBound, offsetBy: -1)...]
        var result: [DiagnosticMessage] = []
        // Каждое «. » либо конечная точка может закрывать путь.
        var ends = tail.indices.filter { tail[$0] == "." }
        ends.reverse()
        for end in ends {
            guard let path = FilePath(String(tail[..<end])) else { continue }
            let rest = tail[tail.index(after: end)...]
            result += messages(head: head, path: path, rest: rest)
        }
        return result
    }

    static func messages(head: String, path: FilePath, rest: Substring) -> [DiagnosticMessage] {
        var result: [DiagnosticMessage] = []
        let error = rest.wholeMatch(of: #/ Error: (?<category>[A-Za-z]+) (?<code>-?[0-9]+)\./#).flatMap { error($0.category, $0.code) }
        switch head {
        case "Launch failed.":
            if let error { result.append(.launchFailed(LaunchFailureDetails(executable: path, error: error))) }
        case "Configuration check failed to start.":
            if let error { result.append(.configurationCheckNotStarted(LaunchFailureDetails(executable: path, error: error))) }
        case "Wireproxy Manager cannot start: single-instance check failed.":
            if let error { result.append(.singleInstanceCheckFailed(SingleInstanceFailureDetails(lockFile: path, error: error))) }
        case "Configuration check timed out.":
            if rest.isEmpty { result.append(.configurationCheckTimedOut(configFile: path)) }
        case "Configuration rejected by wireproxy.":
            if let code = rest.wholeMatch(of: #/ Exit code: (-?[0-9]+)\./#).flatMap({ Int32($0.1) }) {
                result.append(.configurationRejected(PreflightRejectionDetails(configFile: path, cause: .exitCode(code))))
            }
            if let signal = rest.wholeMatch(of: #/ Signal: (-?[0-9]+)\./#).flatMap({ Int32($0.1) }) {
                result.append(.configurationRejected(PreflightRejectionDetails(configFile: path, cause: .signal(signal))))
            }
        default:
            result += refusals(head: head, path: path, rest: rest)
        }
        return result
    }

    static func refusals(head: String, path: FilePath, rest: Substring) -> [DiagnosticMessage] {
        let form = #/(?: Section: \[(?<section>[A-Za-z0-9]+)\]\.)?(?: Key: (?<key>[A-Za-z0-9]+)\.)?(?: Address: (?<address>[^ ]+)\.)?/#
        guard let match = rest.wholeMatch(of: form) else { return [] }
        var section: ConfigSection?
        if let name = match.section {
            guard let found = ConfigSection.allCases.first(where: { $0.canonicalName == name }) else { return [] }
            section = found
        }
        var key: ConfigKey?
        if let name = match.key {
            guard let found = ConfigKey.allCases.first(where: { $0.canonicalName == name }) else { return [] }
            key = found
        }
        var endpoint: SocketEndpoint?
        if let text = match.address {
            guard let parsed = text.wholeMatch(of: address).flatMap({ Self.endpoint(host: $0.host, port: $0.port) }) else { return [] }
            endpoint = parsed
        }
        let details = ConfigRefusalDetails(file: path, section: section, key: key, endpoint: endpoint)
        return ConfigRefusalKind.allCases.compactMap { kind in
            let general = MessageCatalogue.text(for: .configurationRefused(kind: kind, details: nil))
            return general == head ? .configurationRefused(kind: kind, details: details) : nil
        }
    }

    // MARK: - Аргументы процесса

    /// Аргументы процесса из записи экземпляра: принадлежность подтверждается
    /// тем же способом, что у приложения, аргументы берутся у ядра целиком.
    package static func checkArguments(
        appDirectory: URL, readArguments: (Int32) -> [String]? = { SystemProcessInspector.launchArguments(ofPID: $0) }
    ) -> ArgumentsCheck {
        var status = stat()
        if lstat(appDirectory.appendingPathComponent("instance.json").path, &status) != 0, errno == ENOENT { return .noInstance }
        guard case .success(let opened) = InstanceAccess.open(appDirectory) else { return .notVerified }
        defer { close(opened.directory) }
        guard case .own(let owned) = OwnershipVerifier(inspector: SystemProcessInspector(), currentUserID: getuid()).check(opened.record),
            let arguments = readArguments(owned.token.pid), !arguments.isEmpty
        else { return .notVerified }
        // Принадлежность подтверждается и после чтения: аргументы относятся к тому же экземпляру.
        guard case .own(let after) = OwnershipVerifier(inspector: SystemProcessInspector(), currentUserID: getuid()).check(opened.record),
            after.token == owned.token
        else { return .notVerified }
        return Array(arguments.dropFirst()) == ["-c", "/dev/stdin"] ? .expected : .unexpected
    }
}
