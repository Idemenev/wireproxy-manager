import Foundation
import Testing

/// Правила исходников (R-06, R-19): где в коде приложения допустимы сеть,
/// сокеты, запись на диск и в настройки, и чего в нём нет нигде.
struct SourceRule: Sendable {
    var name: String
    /// Регулярные выражения признаков; проверяется код без комментариев. Между
    /// именем функции и скобкой допускаются пробельные символы.
    var patterns: [String]
    /// Начала путей, где признак допустим. Пусто — не допустим нигде.
    var allowedPrefixes: [String]
}

struct Violation: Equatable, CustomStringConvertible {
    var rule: String
    var file: String
    var line: Int

    var description: String { "\(file):\(line): \(rule)" }
}

enum SourceRules {
    static let all: [SourceRule] = [
        SourceRule(
            name: "network API outside the connectivity probe",
            patterns: [
                #"\bURLSession"#, #"\bURLRequest\b"#, #"\bProxyConfiguration\b"#, #"\bNWConnection\b"#,
                #"\bNWListener\b"#, #"\bNWEndpoint\b"#, #"^\s*(@preconcurrency\s+)?import\s+(Network|CFNetwork)\b"#,
                #"\bCFStream"#, #"\bCFSocket"#, #"\bCFHTTP"#,
            ],
            allowedPrefixes: ["Sources/WireproxySystem/Probe/"]
        ),
        SourceRule(
            name: "socket outside process output, listen address probe and connectivity probe",
            patterns: [
                #"\bsocket\s*\("#, #"\bsocketpair\s*\("#, #"\bbind\s*\("#, #"\blisten\s*\("#, #"\baccept\s*\("#, #"\bconnect\s*\("#,
                #"\bgetaddrinfo\s*\("#,
            ],
            allowedPrefixes: [
                "Sources/WireproxySystem/ProcessOutput/",
                "Sources/WireproxySystem/ProcessControl/ListenAddressProbe.swift",
                "Sources/WireproxySystem/Probe/",
            ]
        ),
        SourceRule(
            name: "disk or settings write outside the stores",
            patterns: [
                #"\bUserDefaults\b"#, #"\bCFPreferences"#, #"\.write\s*\(\s*to\s*:"#, #"\bcreateFile\s*\("#,
                #"\bcreateDirectory\s*\("#, #"\bremoveItem\s*\("#, #"\bmoveItem\s*\("#, #"\bcopyItem\s*\("#, #"\breplaceItem"#,
                #"\bsetAttributes\s*\("#, #"forWritingTo\b"#, #"forUpdating\b"#, #"forWritingAtPath\b"#,
                #"forUpdatingAtPath\b"#, #"\bO_CREAT\b"#, #"\bO_WRONLY\b"#, #"\bO_RDWR\b"#, #"\bO_APPEND\b"#,
                #"\bO_TRUNC\b"#, #"\bfopen\s*\("#, #"\bmkdir\s*\("#, #"\brename\s*\("#, #"\bunlink\s*\("#, #"\bf?chmod\s*\("#,
                #"\bftruncate\s*\("#, #"\bNSKeyedArchiver\b"#, #"\bOutputStream\b"#,
            ],
            allowedPrefixes: [
                "Sources/WireproxySystem/Settings/",
                "Sources/WireproxySystem/LogStorage/",
                "Sources/WireproxySystem/ProcessControl/InstanceRecord",
                // Каталог приложения и файл блокировки — объекты contracts/storage.md.
                "Sources/WireproxySystem/AppDirectory.swift",
            ]
        ),
        SourceRule(
            name: "signal by PID or Process.interrupt()/terminate()",
            patterns: [#"\bkill\s*\("#, #"\bkillpg\s*\("#, #"\.interrupt\s*\(\s*\)"#, #"\.terminate\s*\(\s*\)"#],
            allowedPrefixes: []
        ),
    ]

    /// Убирает комментарии: блочные и строчные. Двойная косая черта после
    /// двоеточия — часть адреса в строке, а не комментарий.
    static func strippingComments(_ text: String) -> String {
        var output = ""
        var rest = Substring(text)
        while let start = rest.range(of: "/*") {
            output += rest[..<start.lowerBound]
            guard let end = rest[start.upperBound...].range(of: "*/") else {
                rest = ""
                break
            }
            // Число строк сохраняется, чтобы номера строк в нарушениях были верными.
            output += String(repeating: "\n", count: rest[start.lowerBound..<end.upperBound].filter { $0 == "\n" }.count)
            rest = rest[end.upperBound...]
        }
        output += rest
        return output.components(separatedBy: "\n").map(strippingLineComment).joined(separator: "\n")
    }

    static func strippingLineComment(_ line: String) -> String {
        var searchStart = line.startIndex
        while let range = line.range(of: "//", range: searchStart..<line.endIndex) {
            if range.lowerBound > line.startIndex, line[line.index(before: range.lowerBound)] == ":" {
                searchStart = range.upperBound
                continue
            }
            return String(line[..<range.lowerBound])
        }
        return line
    }

    static func violations(in files: [(path: String, text: String)]) -> [Violation] {
        var found: [Violation] = []
        for rule in all {
            // Простые границы слова: по умолчанию точка между буквами границей не считается.
            let expressions: [Regex<AnyRegexOutput>] = rule.patterns.map { try! Regex($0).wordBoundaryKind(.simple) }
            for file in files where !rule.allowedPrefixes.contains(where: file.path.hasPrefix) {
                let lines = strippingComments(file.text).components(separatedBy: "\n")
                for (index, line) in lines.enumerated() where expressions.contains(where: { line.contains($0) }) {
                    found.append(Violation(rule: rule.name, file: file.path, line: index + 1))
                }
            }
        }
        return found
    }

    /// Модуль проверки соединения (FR-072, R-19): из приложения он получает
    /// только адрес проверки и параметры прокси. К хранилищу логов, настройкам
    /// и состоянию приложения у него доступа нет.
    static let probeIsolationRule = "connectivity probe reaches beyond the check address and proxy parameters"
    static let probePrefix = "Sources/WireproxySystem/Probe/"
    static let probeForbidden = [
        "LogStore", "StoredLogRecord", "LogSource", "DiagnosticMessage", "MessageCatalogue", "SettingsStore", "Settings",
        "Supervisor", "SupervisorStatus", "CheckScheduler", "InstanceRecord", "ManagedProcess", "ConfigSnapshot",
        "UserDefaults", "ProcessInfo", "FileManager", "FileHandle", "NotificationCenter",
    ]

    static func probeIsolationViolations(in files: [(path: String, text: String)]) -> [Violation] {
        let expression = try! Regex(#"\b(\#(probeForbidden.joined(separator: "|")))\b"#).wordBoundaryKind(.simple)
        var found: [Violation] = []
        for file in files where file.path.hasPrefix(probePrefix) {
            for (index, line) in strippingComments(file.text).components(separatedBy: "\n").enumerated() where line.contains(expression) {
                found.append(Violation(rule: probeIsolationRule, file: file.path, line: index + 1))
            }
        }
        return found
    }

    /// Условие компиляции явно выделенной тестовой сборки приложения.
    static let testBuildCondition = "WPM_TEST_BUILD"
    /// Признаки кода, допустимого только в тестовой сборке: подмена каталога приложения.
    static let testBuildOnlyTokens = ["WPM_APP_DIRECTORY"]
    static let testBuildOnlyRule = "test-only override outside the test build"

    /// Строки с признаками тестовой сборки вне блока `#if WPM_TEST_BUILD`.
    /// Ветки `#else` и `#elseif` такого блока тестовой сборкой не считаются.
    static func testBuildOnlyViolations(in files: [(path: String, text: String)]) -> [Violation] {
        var found: [Violation] = []
        for file in files {
            // Для каждого открытого блока условной компиляции: это ветка тестовой сборки?
            var branches: [Bool] = []
            for (index, line) in strippingComments(file.text).components(separatedBy: "\n").enumerated() {
                let directive = line.trimmingCharacters(in: .whitespaces)
                if directive.hasPrefix("#if ") {
                    branches.append(directive.dropFirst(4).trimmingCharacters(in: .whitespaces) == testBuildCondition)
                } else if directive.hasPrefix("#else") {
                    if !branches.isEmpty { branches[branches.count - 1] = false }
                } else if directive.hasPrefix("#endif") {
                    _ = branches.popLast()
                } else if testBuildOnlyTokens.contains(where: line.contains), !branches.contains(true) {
                    found.append(Violation(rule: testBuildOnlyRule, file: file.path, line: index + 1))
                }
            }
        }
        return found
    }

    /// Запасной способ описи состояния (R-19): значение за `Mutex` отражению
    /// языка недоступно, поэтому тип называет в `storedState` каждое такое
    /// поле — по имени.
    static let hiddenStateRule = "state behind Mutex is not named in storedState"

    /// Поля, хранимые за `Mutex`, и поля, названные в `storedState`, — по типам одного файла.
    struct HiddenState: Equatable {
        /// Имя свойства либо, если за `Mutex` структура, имена её полей; со строкой объявления.
        var fields: [String: (names: [String], line: Int)] = [:]
        var reported: [String: [String]] = [:]

        static func == (left: HiddenState, right: HiddenState) -> Bool {
            left.fields.mapValues(\.names) == right.fields.mapValues(\.names) && left.reported == right.reported
        }
    }

    /// Разбирает файл: свойства-члены типа вида `let name = Mutex…` и имена из `storedState`.
    /// Локальный `Mutex` внутри функции — значение на стеке операции: его сверяют вручную (R-19).
    static func hiddenState(in text: String) -> HiddenState {
        let type = try! Regex(#"^(?:\w+ )*(?:class|struct|actor|enum|extension) (\w+)"#)
        let member = try! Regex(#"^ {4}(?:[\w()]+ )*let (\w+) = Mutex\s*[<(](?:(\w+)\(\)\))?"#)
        let field = try! Regex(#"^\s+var (\w+)\b"#)
        let named = try! Regex(#"\("(\w+)","#)
        let lines = strippingComments(text).components(separatedBy: "\n")
        var state = HiddenState()
        var current = ""
        var inSnapshot = false
        for (index, line) in lines.enumerated() {
            if let match = line.firstMatch(of: type), let name = match.output[1].substring {
                current = String(name)
                inSnapshot = false
            }
            if let match = line.firstMatch(of: member), let name = match.output[1].substring {
                var names = [String(name)]
                if let group = match.output[2].substring {
                    // За `Mutex` структура: поля — её переменные.
                    let start = lines.firstIndex { $0.contains("struct \(group) {") } ?? lines.count
                    let body = lines.dropFirst(start + 1).prefix { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("}") }
                    names = body.compactMap { $0.firstMatch(of: field)?.output[1].substring.map(String.init) }
                }
                state.fields[current, default: ([], index + 1)].names += names
            }
            if line.contains("var storedState") { inSnapshot = true }
            if inSnapshot {
                state.reported[current, default: []] += line.matches(of: named).compactMap { $0.output[1].substring.map(String.init) }
            }
        }
        return state
    }

    /// Типы, у которых поля за `Mutex` и поля, названные в `storedState`, не совпадают.
    static func hiddenStateViolations(in files: [(path: String, text: String)]) -> [Violation] {
        var found: [Violation] = []
        for file in files {
            let state = hiddenState(in: file.text)
            for (type, fields) in state.fields.sorted(by: { $0.key < $1.key })
            where Set(fields.names) != Set(state.reported[type] ?? []) {
                found.append(Violation(rule: hiddenStateRule, file: file.path, line: fields.line))
            }
        }
        return found
    }

    /// Поля за `Mutex` по типам во всех файлах.
    static func hiddenStateFields(in files: [(path: String, text: String)]) -> [String: [String]] {
        var fields: [String: [String]] = [:]
        for file in files {
            for (type, value) in hiddenState(in: file.text).fields { fields[type, default: []] += value.names }
        }
        return fields.mapValues { $0.sorted() }
    }

    /// Все исходные файлы каталога `Sources/` репозитория с путями от его корня.
    static func repositorySources() throws -> [(path: String, text: String)] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appendingPathComponent("Sources", isDirectory: true)
        var files: [(path: String, text: String)] = []
        let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let relative = String(url.path.dropFirst(root.path.count + 1))
            files.append((relative, try String(contentsOf: url, encoding: .utf8)))
        }
        return files.sorted { $0.path < $1.path }
    }
}

@Suite struct SourceRulesTests {
    @Test func applicationSourcesFollowTheRules() throws {
        let files = try SourceRules.repositorySources()

        // Обход действительно нашёл исходники приложения.
        #expect(files.contains { $0.path == "Sources/WireproxyCore/Ports/Clock.swift" })
        #expect(files.contains { $0.path.hasPrefix("Sources/WireproxySystem/") })
        #expect(files.contains { $0.path.hasPrefix("Sources/WireproxyManagerApp/") })

        let violations = SourceRules.violations(in: files)
        #expect(violations.isEmpty, "\(violations.map(\.description).joined(separator: "\n"))")
    }

    /// Подтверждающий (T149): правила охватывают каждый каталог итогового
    /// состава `Sources/`, включая хранилище логов, окно логов и показатели, —
    /// и действуют в них так же, как в остальном коде.
    @Test func everySourceDirectoryIsScanned() throws {
        let files = try SourceRules.repositorySources()
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let enumerator = FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)
        var directories = Set<String>()
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            directories.insert(String(url.deletingLastPathComponent().path.dropFirst(root.path.count + 1)) + "/")
        }
        for directory in directories.sorted() {
            #expect(files.contains { $0.path.hasPrefix(directory) }, "\(directory) is not scanned")
        }
        for directory in [
            "Sources/WireproxyCore/Metrics/", "Sources/WireproxyCore/Logs/", "Sources/WireproxySystem/LogStorage/",
            "Sources/WireproxySystem/ProcessInspection/", "Sources/WireproxyManagerApp/LogWindow/", "Sources/wpm-measure/",
        ] {
            #expect(directories.contains(directory), "\(directory) is missing from the source tree")
        }

        // В каталоге показателей сеть, запись на диск и сигнал по PID — нарушения;
        // запись в хранилище логов допустима только в нём.
        let metrics = "Sources/WireproxyCore/Metrics/Example.swift"
        for line in ["let session = URLSession.shared", "try data.write(to: url)", "kill(pid, SIGKILL)"] {
            #expect(!SourceRules.violations(in: [(metrics, line)]).isEmpty, "\(line)")
        }
        #expect(SourceRules.violations(in: [("Sources/WireproxySystem/LogStorage/Example.swift", "try data.write(to: url)")]).isEmpty)
    }

    @Test func stateBehindAMutexIsReportedForTheInventory() throws {
        let sources = try SourceRules.repositorySources()
        let violations = SourceRules.hiddenStateViolations(in: sources)
        #expect(violations.isEmpty, "\(violations.map(\.description).joined(separator: "\n"))")

        // Снимки привязаны к типам и полям: тот же перечень сверяет обход состояния
        // (`StateInventoryTests.snapshots`). Новое поле за `Mutex` меняет его.
        #expect(
            SourceRules.hiddenStateFields(in: sources) == [
                "LaunchCancellation": ["cancelled"],
                "DeferredTermination": ["held", "isReleased"],
                "SystemPreflightRunner": ["busy", "current"],
                "ProcessExitMonitor": ["finished"],
                "OutputReader": ["finished", "started"],
                "FileInstanceLock": ["descriptor"],
                "SegmentedLogStore": ["current", "isStopped", "segments"],
                "LogPipeline": ["assembler"],
                "QueuedLogStore": ["pending"],
                "LogFeed": ["isOpen", "isScheduled", "isStale", "records", "through"],
                "ProbeAttempt": ["continuation", "isDelivered", "isStarted", "outcome"],
                "CheckGate": [
                    "isPreparingRestart", "isWakePending", "pending", "period", "permit", "running", "runningSince", "startNotAfter",
                    "wasInterrupted",
                ],
            ])
    }

    @Test func mutexWithoutStoredStateIsFlagged() {
        let path = "Sources/WireproxyCore/Supervisor/Example.swift"
        let hidden = "final class Example: Sendable {\n    private let count = Mutex(0)\n}\n"
        #expect(
            SourceRules.hiddenStateViolations(in: [(path, hidden)]) == [Violation(rule: SourceRules.hiddenStateRule, file: path, line: 2)])
        #expect(SourceRules.hiddenStateViolations(in: [(path, "    private let token = Mutex<Int?>(nil)\n")]).count == 1)

        // Снимок называет поле по имени; упоминание в комментарии объявлением не считается.
        func snapshot(_ body: String) -> String {
            "extension Example: StoredStateReporting {\n    var storedState: [(name: String, value: Any)] { \(body) }\n}\n"
        }
        #expect(SourceRules.hiddenStateViolations(in: [(path, hidden + snapshot(#"[("count", count.withLock { $0 })]"#))]).isEmpty)
        #expect(SourceRules.hiddenStateViolations(in: [(path, hidden + "// var storedState\n")]).count == 1)
        // Пустой снимок и снимок с другим именем поля не называют: это нарушение.
        #expect(SourceRules.hiddenStateViolations(in: [(path, hidden + snapshot("[]"))]).count == 1)
        #expect(SourceRules.hiddenStateViolations(in: [(path, hidden + snapshot(#"[("total", 0)]"#))]).count == 1)
        // За `Mutex` структура: снимок называет каждое её поле.
        let grouped = """
            final class Example: Sendable {
                private struct State {
                    var started = false
                    var finished = false
                }

                private let state = Mutex(State())
            }

            """
        let both = snapshot(#"state.withLock { [("started", $0.started), ("finished", $0.finished)] }"#)
        #expect(SourceRules.hiddenStateViolations(in: [(path, grouped + both)]).isEmpty)
        #expect(SourceRules.hiddenStateViolations(in: [(path, grouped + snapshot(#"[("started", true)]"#))]).count == 1)
        // `Mutex` только в комментарии состоянием не считается.
        #expect(SourceRules.hiddenStateViolations(in: [(path, "// let count = Mutex(0)\nstruct Plain {}\n")]).isEmpty)
    }

    @Test func connectivityProbeSeesOnlyTheCheckAddressAndProxyParameters() throws {
        let sources = try SourceRules.repositorySources()
        // Модуль пробы существует: правило действительно что-то проверяет.
        #expect(sources.contains { $0.path.hasPrefix(SourceRules.probePrefix) })
        let violations = SourceRules.probeIsolationViolations(in: sources)
        #expect(violations.isEmpty, "\(violations.map(\.description).joined(separator: "\n"))")

        let probe = "Sources/WireproxySystem/Probe/TunnelProbe.swift"
        for line in [
            "let store: any LogStore", "let records: [StoredLogRecord] = []", "let settings = Settings.load(from: store)",
            "UserDefaults.standard.string(forKey: \"checkURL\")", "let status: SupervisorStatus", "ProcessInfo.processInfo.environment",
        ] {
            #expect(SourceRules.probeIsolationViolations(in: [(probe, line)]).count == 1, "\(line)")
            #expect(SourceRules.probeIsolationViolations(in: [("Sources/WireproxyCore/Connectivity/CheckScheduler.swift", line)]).isEmpty)
        }
        // Адрес проверки и параметры прокси — допустимы.
        #expect(SourceRules.probeIsolationViolations(in: [(probe, "let url = request.checkURL; let port = request.proxyPort")]).isEmpty)
    }

    static func rules(violatedBy text: String, at path: String) -> Set<String> {
        Set(SourceRules.violations(in: [(path, text)]).map(\.rule))
    }

    @Test(arguments: [
        "let session = URLSession(configuration: .ephemeral)",
        "import Network",
        "var request = URLRequest(url: url)",
        "let connection = NWConnection(host: host, port: port, using: .tcp)",
    ])
    func networkAPIIsAllowedOnlyInTheProbe(line: String) {
        let rule = "network API outside the connectivity probe"
        #expect(Self.rules(violatedBy: line, at: "Sources/WireproxyCore/Connectivity/CheckScheduler.swift").contains(rule))
        #expect(Self.rules(violatedBy: line, at: "Sources/WireproxyManagerApp/Composition.swift").contains(rule))
        #expect(Self.rules(violatedBy: line, at: "Sources/WireproxySystem/LogStorage/SegmentedLogStore.swift").contains(rule))
        #expect(!Self.rules(violatedBy: line, at: "Sources/WireproxySystem/Probe/TunnelProbe.swift").contains(rule))
    }

    @Test(arguments: [
        "let descriptor = socket(AF_INET, SOCK_STREAM, 0)",
        "guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &pair) == 0 else { return }",
        "if bind(descriptor, pointer, length) != 0 { return }",
        "let client = accept(listener, nil, nil)",
        "let descriptor = socket (AF_INET, SOCK_STREAM, 0)",
        "if bind\t(descriptor, pointer, length) != 0 { return }",
        "let status = connect  (descriptor, pointer, length)",
    ])
    func socketsAreAllowedOnlyInOutputAndProbes(line: String) {
        let rule = "socket outside process output, listen address probe and connectivity probe"
        #expect(Self.rules(violatedBy: line, at: "Sources/WireproxySystem/ProcessControl/ProcessLauncher.swift").contains(rule))
        #expect(Self.rules(violatedBy: line, at: "Sources/wpm-measure/Sampler.swift").contains(rule))
        #expect(!Self.rules(violatedBy: line, at: "Sources/WireproxySystem/ProcessOutput/OutputSocketPair.swift").contains(rule))
        #expect(!Self.rules(violatedBy: line, at: "Sources/WireproxySystem/ProcessControl/ListenAddressProbe.swift").contains(rule))
    }

    @Test(arguments: [
        "UserDefaults.standard.set(1, forKey: \"launchCount\")",
        "try data.write(to: url)",
        "FileManager.default.createFile(atPath: path, contents: data)",
        "let descriptor = open(path, O_WRONLY | O_CREAT, 0o600)",
        "let handle = try FileHandle(forWritingTo: url)",
        "try FileManager.default.removeItem(at: url)",
        "FileManager.default.createFile (atPath: path, contents: data)",
        "try data.write (to: url)",
        "if mkdir\t(path, 0o700) != 0 { return }",
        "_ = unlink (path)",
    ])
    func diskAndSettingsWritesAreAllowedOnlyInTheStores(line: String) {
        let rule = "disk or settings write outside the stores"
        #expect(Self.rules(violatedBy: line, at: "Sources/WireproxyCore/Supervisor/Supervisor.swift").contains(rule))
        #expect(Self.rules(violatedBy: line, at: "Sources/WireproxySystem/Probe/TunnelProbe.swift").contains(rule))
        #expect(Self.rules(violatedBy: line, at: "Sources/WireproxyManagerApp/AppDelegate.swift").contains(rule))
        #expect(Self.rules(violatedBy: line, at: "Sources/wpm-config-check/main.swift").contains(rule))
        #expect(!Self.rules(violatedBy: line, at: "Sources/WireproxySystem/Settings/UserDefaultsSettingsStore.swift").contains(rule))
        #expect(!Self.rules(violatedBy: line, at: "Sources/WireproxySystem/LogStorage/SegmentedLogStore.swift").contains(rule))
        #expect(!Self.rules(violatedBy: line, at: "Sources/WireproxySystem/ProcessControl/InstanceRecordFileStore.swift").contains(rule))
    }

    @Test(arguments: [
        "kill(pid, SIGINT)",
        "_ = Darwin.kill(process.processIdentifier, SIGKILL)",
        "process.interrupt()",
        "process.terminate()",
        "task.terminate( )",
        "kill (pid, SIGINT)",
        "kill\t(pid, SIGKILL)",
        "process.interrupt ()",
        "process.terminate ( )",
    ])
    func signalsByPIDAreNotAllowedAnywhere(line: String) {
        let rule = "signal by PID or Process.interrupt()/terminate()"
        for path in [
            "Sources/WireproxySystem/ProcessControl/AuditTokenSignalSender.swift",
            "Sources/WireproxySystem/ProcessControl/ProcessLauncher.swift",
            "Sources/WireproxySystem/Probe/TunnelProbe.swift",
            "Sources/WireproxyManagerApp/Composition.swift",
            "Sources/wpm-measure/main.swift",
        ] {
            #expect(Self.rules(violatedBy: line, at: path).contains(rule))
        }
    }

    @Test func allowedCodeAndCommentsAreNotFlagged() {
        let text = """
            // kill(pid, SIGINT) не используется нигде; NWConnection — только в пробе.
            /* process.terminate()
               UserDefaults.standard */
            NSApplication.shared.terminate(nil)
            NSApplication.shared.terminate (nil)
            let skill = skills (for: user)
            let outcome = proc_signal_with_audittoken(&token, SIGKILL)
            let defaultCheckURL = URL(string: "https://www.gstatic.com/generate_204")!
            let data = try Data(contentsOf: url)
            let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            """
        #expect(SourceRules.violations(in: [("Sources/WireproxyCore/Example.swift", text)]) == [])
    }

    @Test func violationReportsFileAndLine() {
        let text = "import Foundation\n/* block\n comment */\n\nfunc stop() {\n    kill(pid, SIGINT) // nope\n}\n"
        #expect(
            SourceRules.violations(in: [("Sources/WireproxyCore/Example.swift", text)]) == [
                Violation(
                    rule: "signal by PID or Process.interrupt()/terminate()",
                    file: "Sources/WireproxyCore/Example.swift", line: 6)
            ])
    }

    // MARK: - Подмена каталога приложения — только в тестовой сборке (R-09)

    static func testBuildViolationLines(_ text: String) -> [Int] {
        SourceRules.testBuildOnlyViolations(in: [("Sources/WireproxyManagerApp/Composition.swift", text)]).map(\.line)
    }

    @Test func directoryOverrideOutsideTheTestBuildIsFlagged() {
        let plain = """
            static func appDirectory() -> AppDirectory {
                if let path = ProcessInfo.processInfo.environment["WPM_APP_DIRECTORY"] {
                    return AppDirectory(url: URL(fileURLWithPath: path))
                }
                return AppDirectory(url: AppDirectory.defaultURL())
            }
            """
        #expect(Self.testBuildViolationLines(plain) == [2])
        #expect(
            SourceRules.testBuildOnlyViolations(in: [("Sources/WireproxySystem/AppDirectory.swift", plain)]) == [
                Violation(rule: SourceRules.testBuildOnlyRule, file: "Sources/WireproxySystem/AppDirectory.swift", line: 2)
            ])
    }

    @Test func directoryOverrideIsAllowedOnlyInTheTestBuildBranch() {
        let guarded = """
            #if WPM_TEST_BUILD
            let path = environment["WPM_APP_DIRECTORY"]
            #if os(macOS)
            let again = environment["WPM_APP_DIRECTORY"]
            #endif
            #endif
            """
        #expect(Self.testBuildViolationLines(guarded) == [])

        let otherBranches = """
            #if WPM_TEST_BUILD
            let allowed = environment["WPM_APP_DIRECTORY"]
            #else
            let inElse = environment["WPM_APP_DIRECTORY"]
            #endif
            let afterBlock = environment["WPM_APP_DIRECTORY"]
            #if DEBUG
            let inDebug = environment["WPM_APP_DIRECTORY"]
            #endif
            #if !WPM_TEST_BUILD
            let inNegated = environment["WPM_APP_DIRECTORY"]
            #endif
            """
        #expect(Self.testBuildViolationLines(otherBranches) == [4, 6, 8, 11])
    }

    @Test func directoryOverrideNameInCommentsIsNotFlagged() {
        let text = """
            /// Переменная `WPM_APP_DIRECTORY` действует только в тестовой сборке.
            let directory = AppDirectory(url: AppDirectory.defaultURL()) // не WPM_APP_DIRECTORY
            """
        #expect(Self.testBuildViolationLines(text) == [])
    }

    @Test func regularApplicationBuildHasNoDirectoryOverride() throws {
        let files = try SourceRules.repositorySources()

        // Подмена существует — в тестовой сборке, — поэтому проверка не пустая.
        #expect(files.contains { file in SourceRules.testBuildOnlyTokens.contains(where: file.text.contains) })
        let violations = SourceRules.testBuildOnlyViolations(in: files)
        #expect(violations.isEmpty, "\(violations.map(\.description).joined(separator: "\n"))")
    }
}
