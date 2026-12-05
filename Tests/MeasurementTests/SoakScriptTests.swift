import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Продолжительный прогон (T151): `Scripts/soak.sh` с подставным `curl` в
/// `PATH` — сеть, Manager и wireproxy не затрагиваются. Скрипт не шлёт
/// сигналов Manager и wireproxy и пишет только в новый каталог вне репозитория.
@Suite(.serialized) struct SoakScriptTests {
    static var script: String { NetworkScriptsTests.root.appendingPathComponent("Scripts/soak.sh").path }

    /// Подставной `curl`: прямой запрос адреса — IP; запрос адреса через прокси
    /// — отказ (код 7); загрузка в stdout — бесконечный поток; проба — 200.
    /// Загрузка (`--limit-rate`) — процесс, который ждёт и ничего не выводит;
    /// с `WPM_FAKE_STALL=1` — то же под меткой `-stalled`.
    static let fakeCurl = #"""
        #!/bin/bash
        args="$*"
        status() { [[ "$args" == *"%{http_code}"* ]] && printf '\n%s' "$1"; return 0; }
        case "$args" in *"--noproxy *"*) printf '203.0.113.5'; status 200; exit 0 ;; esac
        case "$args" in *"/ip"*) exit 7 ;; esac
        if [[ "$args" == *"--limit-rate"* ]]; then
            if [ "${WPM_FAKE_STALL:-}" = 1 ]; then exec -a "$0-stalled" /bin/sleep 60; fi
            exec -a "$0-transfer" /bin/sleep 60
        fi
        printf '200 1 0.001'
        """#

    struct Stand {
        let temporary: TemporaryDirectory
        var bin: URL { temporary.url.appendingPathComponent("bin") }
        var output: URL { temporary.url.appendingPathComponent("out") }
        var app: URL { temporary.url.appendingPathComponent("app") }

        init() throws {
            temporary = try TemporaryDirectory(prefix: "wpm-soak")
            try FileManager.default.createDirectory(at: temporary.url.appendingPathComponent("bin"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: temporary.url.appendingPathComponent("app"), withIntermediateDirectories: true)
            let curl = temporary.url.appendingPathComponent("bin/curl")
            try Data(SoakScriptTests.fakeCurl.utf8).write(to: curl)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: curl.path)
        }

        func environment(phase: Int) throws -> [String: String] {
            [
                "PATH": "\(bin.path):/usr/bin:/bin", "WPM_MEASURE": try FakeWireproxyInstallation.builtProductURL(named: "wpm-measure").path,
                "WPM_SOAK_PHASE_SECONDS": "\(phase)", "WPM_SOAK_UNATTENDED": "1", "WPM_SOAK_AWAIT_SECONDS": "1",
                "WPM_SOAK_APP_DIRECTORY": app.path, "WPM_SOAK_PROBE_URL": "http://127.0.0.1:9/probe",
            ]
        }

        func lines(_ name: String) -> [String] {
            ((try? String(contentsOf: output.appendingPathComponent(name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }

        /// Фоновые циклы скрипта останавливаются только файлом остановки; ждать,
        /// пока процессов скрипта с этим каталогом не останется (только чтение).
        func stopLeftovers() {
            FileManager.default.createFile(atPath: output.appendingPathComponent("stop").path, contents: nil)
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline,
                let found = try? NetworkScriptsTests.run("/usr/bin/pgrep", ["-f", output.path]), !found.output.isEmpty
            {
                usleep(200_000)
            }
        }
    }

    @Test func wrongArgumentsAreRefused() throws {
        let outcome = try NetworkScriptsTests.run("/bin/bash", [Self.script, "http://127.0.0.1:9/big"])
        #expect(outcome.exitCode == 64)
    }

    /// Записи прогона содержат адреса и сведения о сети пользователя: внутрь
    /// репозитория и в существующий каталог скрипт не пишет.
    @Test func theOutputMustBeNewAndOutsideTheRepository() throws {
        let inside = NetworkScriptsTests.root.appendingPathComponent("specs/soak-\(UUID().uuidString)").path
        let refused = try NetworkScriptsTests.run("/bin/bash", [Self.script, "http://127.0.0.1:9/big", "http://127.0.0.1:9/ip", inside])
        #expect(refused.exitCode == 2)
        #expect(refused.output.contains("inside a repository"))
        #expect(!FileManager.default.fileExists(atPath: inside))

        let existing = try TemporaryDirectory(prefix: "wpm-soak")
        let again = try NetworkScriptsTests.run(
            "/bin/bash", [Self.script, "http://127.0.0.1:9/big", "http://127.0.0.1:9/ip", existing.url.path])
        #expect(again.exitCode == 2)
        #expect(again.output.contains("already exists"))
    }

    /// Регрессия (ревью Polish №1, замечание 10): каталог через символическую
    /// ссылку на каталог репозитория — тоже внутри репозитория.
    @Test func aSymbolicLinkIntoTheRepositoryIsRefused() throws {
        let stand = try Stand()
        let link = stand.temporary.url.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: NetworkScriptsTests.root.appendingPathComponent(".build"))
        let target = link.appendingPathComponent("soak-\(UUID().uuidString)")
        let refused = try NetworkScriptsTests.run(
            "/bin/bash", [Self.script, "http://127.0.0.1:9/big", "http://127.0.0.1:9/ip", target.path], environment: try stand.environment(phase: 4))
        defer { try? FileManager.default.removeItem(at: NetworkScriptsTests.root.appendingPathComponent(".build/\(target.lastPathComponent)")) }
        #expect(refused.exitCode == 2)
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    /// Регрессия (замечание 7): ответ через прокси — ошибка, прямой — IP;
    /// это не «другой адрес», а «неизвестно».
    @Test(.timeLimit(.minutes(2))) func aFailedProxyRequestIsUnknownAndNotDifferent() throws {
        let stand = try Stand()
        defer { stand.stopLeftovers() }
        let outcome = try NetworkScriptsTests.run(
            "/bin/bash", [Self.script, "http://127.0.0.1:9/big", "http://127.0.0.1:9/ip", stand.output.path],
            environment: try stand.environment(phase: 4))
        #expect(outcome.exitCode == 0, "\(outcome.output)")
        let addresses = stand.lines("addresses.txt")
        #expect(!addresses.isEmpty)
        #expect(addresses.allSatisfy { $0.contains("http=unknown socks5=unknown") }, "\(addresses)")
    }

    /// Сравнение адресов (замечание 7; ревью Polish №2, замечание 2):
    /// `different` — только для двух успешных ответов с корректными IP,
    /// разобранными системным парсером; адреса сравниваются в нормальной форме.
    @Test(arguments: [
        ("0 203.0.113.5 0 198.51.100.7", "different"), ("0 203.0.113.5 0 203.0.113.5", "same"),
        ("0 2001:db8::1 0 2001:db8::2", "different"), ("0 203.0.113.5 7 unavailable", "unknown"),
        ("0 203.0.113.5 0 '<html>'", "unknown"), ("0 203.0.113.5 0 999.1.1.1", "unknown"), ("6 '' 0 203.0.113.5", "unknown"),
        ("0 2001:db8::1 0 2001:db8:::1", "unknown"), ("0 2001:DB8:0:0:0:0:0:1 0 2001:db8::1", "same"),
        ("0 203.0.113.5 0 2001:db8::1", "different"),
        // После ревью Polish №3: пробелы обрезаются только по краям ответа;
        // внутренний пробел — не адрес; IPv4-mapped IPv6 — тот же IPv4.
        ("0 203.0.113.5 0 '198.51. 100.7'", "unknown"), ("0 203.0.113.5 0 ::ffff:203.0.113.5", "same"),
        ("0 ::ffff:203.0.113.5 0 198.51.100.7", "different"), ("0 $' 203.0.113.5\\n' 0 203.0.113.5", "same"),
    ])
    func addressesDifferOnlyForTwoValidAnswers(arguments: String, expected: String) throws {
        let measure = try FakeWireproxyInstallation.builtProductURL(named: "wpm-measure").path
        let outcome = try NetworkScriptsTests.run(
            "/bin/bash", ["-c", ". '\(Self.script)'; MEASURE='\(measure)'; address_verdict \(arguments)"])
        #expect(outcome.exitCode == 0)
        #expect(outcome.output.trimmingCharacters(in: .whitespacesAndNewlines) == expected)
    }

    /// Регрессия (замечание 9): Control-C (SIGINT скрипту) прекращает фоновую
    /// нагрузку, в том числе идущие загрузки; процессов `curl` не остаётся.
    @Test(.timeLimit(.minutes(2))) func anInterruptStopsTheBackgroundLoad() throws {
        let stand = try Stand()
        defer { stand.stopLeftovers() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [Self.script, "http://127.0.0.1:9/big", "http://127.0.0.1:9/ip", stand.output.path]
        process.environment = try stand.environment(phase: 3600)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let token = try TestProcessSignals.system.token(process.processIdentifier)
        defer { TestProcessSignals.system.terminate(token) }
        // Нагрузка идёт: пробы записаны, загрузки начаты.
        let started = Date().addingTimeInterval(20)
        while stand.lines("probe.txt").count < 4, Date() < started { usleep(100_000) }
        #expect(stand.lines("probe.txt").count >= 4)

        #expect(TestProcessSignals.system.send(.interrupt, to: token) == .delivered)
        let limit = Date().addingTimeInterval(20)
        while process.isRunning, Date() < limit { usleep(50_000) }
        #expect(!process.isRunning, "the script did not end after SIGINT")

        // После выхода записи не растут и подставных `curl` не осталось.
        let probes = stand.lines("probe.txt").count
        let bulk = stand.lines("bulk.txt").count
        usleep(1_500_000)
        #expect(stand.lines("probe.txt").count == probes)
        #expect(stand.lines("bulk.txt").count == bulk)
        // Идущая загрузка прервана остановкой, а не дошла до срока.
        #expect(stand.lines("bulk.txt").contains { $0.hasSuffix(" stopped") }, "\(stand.lines("bulk.txt"))")
        #expect(stand.lines("steps.txt").contains { $0.hasSuffix(" interrupted") })
        let leftovers = try NetworkScriptsTests.run("/usr/bin/pgrep", ["-f", stand.bin.appendingPathComponent("curl").path])
        #expect(leftovers.output.isEmpty, "curl processes are still running: \(leftovers.output)")
    }

    /// Регрессия (ревью Polish №2, замечание 2): ответ сервиса адреса с
    /// ошибкой HTTP — не адрес, итог `unknown`.
    @Test(.timeLimit(.minutes(2))) func anAddressAnswerWithAnHTTPErrorIsUnknown() throws {
        let stand = try Stand()
        defer { stand.stopLeftovers() }
        // Прямой запрос — 500 с телом-адресом, через прокси — 200 с другим адресом.
        let curl = stand.bin.appendingPathComponent("curl")
        try Data(Self.fakeCurl.replacingOccurrences(of: "*\"/ip\"*) exit 7 ;;", with: "*\"/ip\"*) printf '198.51.100.7'; status 200; exit 0 ;;")
            .replacingOccurrences(of: "printf '203.0.113.5'; status 200", with: "printf '203.0.113.5'; status 500").utf8).write(to: curl)
        let outcome = try NetworkScriptsTests.run(
            "/bin/bash", [Self.script, "http://127.0.0.1:9/big", "http://127.0.0.1:9/ip", stand.output.path],
            environment: try stand.environment(phase: 4))
        #expect(outcome.exitCode == 0, "\(outcome.output)")
        let addresses = stand.lines("addresses.txt")
        #expect(!addresses.isEmpty)
        #expect(addresses.allSatisfy { $0.contains("http=unknown socks5=unknown") }, "\(addresses)")
    }

    /// Регрессия (ревью Polish №2, замечание 3): 60 минут фазы 2 — от
    /// подтверждения открытия окна логов; отметки Restart и смены экземпляра — отдельно.
    @Test(.timeLimit(.minutes(2))) func phaseTwoCountsFromTheOpenedLogWindow() throws {
        let stand = try Stand()
        defer { stand.stopLeftovers() }
        let outcome = try NetworkScriptsTests.run(
            "/bin/bash", [Self.script, "http://127.0.0.1:9/big", "http://127.0.0.1:9/ip", stand.output.path],
            environment: try stand.environment(phase: 4))
        #expect(outcome.exitCode == 0, "\(outcome.output)")
        let steps = stand.lines("steps.txt")
        func stamp(_ suffix: String) -> UInt64? {
            steps.first { $0.hasSuffix(suffix) }.flatMap { UInt64($0.split(separator: " ")[0]) }
        }
        let restart = try #require(stamp(" step restart-chosen confirmed"))
        let opened = try #require(stamp(" step log-window-opened confirmed"))
        let phaseTwo = try #require(stamp(" phase2-started"))
        let end = try #require(stamp(" end"))
        #expect(steps.contains { $0.hasSuffix("instance-replaced") })
        #expect(restart <= opened && opened <= phaseTwo)
        #expect(end - phaseTwo >= 4_000_000_000)
    }

    /// Регрессия (ревью Polish №2, замечание 4): загрузка без входящих данных
    /// прекращается по Control-C сразу, а не по сроку curl. Регрессия (ревью
    /// Polish №3): то же, если скрипт запущен с игнорируемым SIGTERM
    /// (`trap '' TERM` в вызывающей оболочке) — игнорирование наследуется
    /// загрузкой, пока обёртка не вернёт обработку по умолчанию.
    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func anInterruptStopsAStalledTransfer(ignoringTerminate: Bool) throws {
        let stand = try Stand()
        defer { stand.stopLeftovers() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        let arguments = [Self.script, "http://127.0.0.1:9/big", "http://127.0.0.1:9/ip", stand.output.path]
        // `exec` сохраняет PID: сигнал ниже — тому же процессу, уже скрипту.
        process.arguments = ignoringTerminate ? ["-c", "trap '' TERM; exec /bin/bash \"$@\"", "bash"] + arguments : arguments
        var environment = try stand.environment(phase: 3600)
        environment["WPM_FAKE_STALL"] = "1"
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Токен — после `exec`, когда идут пробы: версия PID при `exec` меняется.
        let started = Date().addingTimeInterval(20)
        while stand.lines("probe.txt").count < 4, Date() < started { usleep(100_000) }
        let token = try TestProcessSignals.system.token(process.processIdentifier)
        defer { TestProcessSignals.system.terminate(token) }
        #expect(TestProcessSignals.system.send(.interrupt, to: token) == .delivered)
        let limit = Date().addingTimeInterval(10)
        while process.isRunning, Date() < limit { usleep(50_000) }
        #expect(!process.isRunning, "the script did not end after SIGINT with a stalled transfer")
        let stalled = try NetworkScriptsTests.run("/usr/bin/pgrep", ["-f", stand.bin.appendingPathComponent("curl-stalled").path])
        #expect(stalled.output.isEmpty, "stalled transfers are still running: \(stalled.output)")
    }

    /// Регрессия (ревью Polish №2, замечание 5): унаследованный расширенный
    /// список доступа не попадает на каталог результата и его файлы.
    @Test(.timeLimit(.minutes(2))) func anInheritedAccessControlListIsRemovedBeforeTheFirstRecord() throws {
        let stand = try Stand()
        defer { stand.stopLeftovers() }
        let parent = stand.temporary.url.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let allow = try NetworkScriptsTests.run("/bin/chmod", ["+a", "everyone allow read,list,search,file_inherit,directory_inherit", parent.path])
        try #require(allow.exitCode == 0, "\(allow.output)")
        let output = parent.appendingPathComponent("out")
        let outcome = try NetworkScriptsTests.run(
            "/bin/bash", [Self.script, "http://127.0.0.1:9/big", "http://127.0.0.1:9/ip", output.path],
            environment: try stand.environment(phase: 4))
        FileManager.default.createFile(atPath: output.appendingPathComponent("stop").path, contents: nil)
        #expect(outcome.exitCode == 0, "\(outcome.output)")
        // Сам каталог и его файлы; `..` — общий родитель с ACL — не в счёт.
        let directory = try NetworkScriptsTests.run("/bin/ls", ["-lde", output.path])
        let files = try NetworkScriptsTests.run("/bin/ls", ["-le", output.path])
        let listing = directory.output + files.output
        let entries = listing.split(separator: "\n").filter { $0.trimmingCharacters(in: .whitespaces).first?.isNumber == true }
        #expect(!files.output.isEmpty)
        #expect(entries.isEmpty, "access control entries remain: \(listing)")
    }
}
