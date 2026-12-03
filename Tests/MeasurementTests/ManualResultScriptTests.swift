import Foundation
import Testing
import TestSupport

/// Скрипты замеров срока (P1.1, P1.8; SC-004, FR-068; quickstart.md,
/// «Предел автоматического обнаружения потери соединения»): итоговый вердикт
/// по сохранённым файлам замера. PASS — только при подтверждённых
/// приостановке, нажатии, возобновлении по команде, запланированных
/// интервалах подготовки, том же экземпляре Manager и полном наборе строк;
/// FAIL — по опозданию при подтверждённых приостановке и нажатии; остальное —
/// NOT COUNTED. Приложение не запускается, сигналы не отправляются.
@Suite struct ManualResultScriptTests {
    static let manual = "check-manual-result.sh"
    static let automatic = "check-loss-detection.sh"
    static let identity = "pid=84179 pid_version=7 start=1796285055.297761\n"

    /// Монотонные отметки замеров, наносекунды от `base`.
    static let base: UInt64 = 1_000_000_000_000
    static func at(_ seconds: Double) -> UInt64 { UInt64(Int64(base) + Int64((seconds * 1e9).rounded())) }

    /// Автоматический замер: первое нажатие — 0 с, второе (P) — 6,1 с, чтение
    /// значка «доступно» — 12,15 с, приостановка (S) — 12,2 с; значок сменился
    /// в наблюдении 71,49 — 71,5 с: 65,4 с от P, 59,3 с от S.
    static let automaticFiles: [String: String] = [
        "prepare.txt": "first_press_ns=\(at(0))\nsecond_press_ns=\(at(6.1))\navailable_read_ns=\(at(12.15))\n",
        "suspension.txt": "keeper_pid=901\npid=72902\npid_version=11\nstop_announced\nsuspended_at_ns=\(at(12.2))\nstopped_seen_at_ns=\(at(12.2) + 3)\nresumed_by=command\nresumed_at_ns=\(at(72))\nresumed=confirmed\n",
        "observe.txt": "observation start_ns=\(at(71.4)) end_ns=\(at(71.41)) content=incomplete icon=Wireproxy running, connection available\nobservation start_ns=\(at(71.49)) end_ns=\(at(71.5)) content=complete icon=Wireproxy running, connection unavailable\nmenu_complete=yes\nsince_ns=\(at(12.2) + 3)\nelapsed_ns=\(at(71.5) - at(12.2) - 3)\nverdict=PASS\n",
    ]

    /// Ручной замер: подготовительное нажатие (P) — 0 с, приостановка — 6,6 с,
    /// измеряемое нажатие (Pm) — 7,0 с, результат — 12,4 с.
    static let manualFiles: [String: String] = [
        "prepare.txt": "prepared_press_ns=\(at(0))\n",
        "suspension.txt": "keeper_pid=901\npid=72902\npid_version=11\nstop_announced\nsuspended_at_ns=\(at(6.6))\nstopped_seen_at_ns=\(at(6.6) + 3)\nresumed_by=command\nresumed_at_ns=\(at(13))\nresumed=confirmed\n",
        "observe.txt": "press_started_ns=\(at(7))\npressed=Check Now\nobservation start_ns=\(at(12.39)) end_ns=\(at(12.4)) content=complete icon=Wireproxy running, connection unavailable\nsince_ns=\(at(7))\nelapsed_ns=\(at(12.4) - at(7))\nverdict=PASS\n",
    ]

    /// Файлы замера; `changes` — замены строк в них.
    static func evaluate(_ script: String, _ changes: [String: String?] = [:], environment: [String: String] = [:], workingDirectory: String? = nil
    ) throws -> NetworkScriptsTests.Outcome {
        let directory = try TemporaryDirectory(prefix: "wpm-result")
        var files = (script == manual ? manualFiles : automaticFiles).merging([
            "identity-before.txt": identity,
            "identity-after.txt": identity,
        ]) { $1 }
        for (file, replacement) in changes {
            let parts = file.split(separator: "#", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                // «файл#старое» → новое; nil — строка удаляется.
                files[parts[0]] = files[parts[0]]?.replacingOccurrences(of: parts[1] + "\n", with: replacement.map { $0 + "\n" } ?? "")
            } else if let replacement {
                files[file] = replacement
            } else {
                files[file] = nil
            }
        }
        for (name, text) in files {
            try Data(text.utf8).write(to: directory.url.appendingPathComponent(name))
        }
        // Каталог живёт до конца скрипта: иначе он может быть удалён раньше.
        return try withExtendedLifetime(directory) {
            let arguments = [NetworkScriptsTests.root.appendingPathComponent("Scripts/\(script)").path, "--evaluate", directory.url.path]
            // Уже собранная утилита замеров: тесты её не пересобирают.
            let environment = ["WPM_MEASURE": try FakeWireproxyInstallation.builtProductURL(named: "wpm-measure").path].merging(environment) { $1 }
            guard let workingDirectory else {
                return try NetworkScriptsTests.run("/bin/bash", arguments, environment: environment)
            }
            // Скрипт запускается из заданной рабочей папки.
            return try NetworkScriptsTests.run(
                "/bin/bash", ["-c", "cd -- \"$1\" && shift && exec /bin/bash \"$@\"", "bash", workingDirectory] + arguments,
                environment: environment)
        }
    }

    @Test(arguments: [manual, automatic])
    func aConfirmedMeasurementWithinTheLimitPasses(script: String) throws {
        let outcome = try Self.evaluate(script)
        #expect(outcome.exitCode == 0, "\(outcome.output)")
        #expect(outcome.output.contains("PASS"))
    }

    @Test func aLateResultOfAConfirmedManualMeasurementFails() throws {
        let outcome = try Self.evaluate(Self.manual, ["observe.txt#verdict=PASS": "verdict=FAIL"])
        #expect(outcome.exitCode == 1)
        #expect(outcome.output.contains("FAIL"))
    }

    /// Автоматический замер без результата: последнее наблюдение начато через
    /// `after` секунд после отправки `SIGSTOP` (12,2 с); остановка
    /// подтверждена через `stoppedAfter` секунд после неё. Отсчёт наблюдения —
    /// от подтверждённой остановки либо, с `sinceSignal`, от отправки сигнала.
    static func noResult(after: Double, stoppedAfter: Double, sinceSignal: Bool = false) -> [String: String?] {
        let since = sinceSignal ? at(12.2) : at(12.2 + stoppedAfter)
        let observe = "observation start_ns=\(at(12.2 + after)) end_ns=\(at(12.2 + after + 0.01)) content=incomplete icon=Wireproxy running, connection available\nmenu_complete=unreadable\nsince_ns=\(since)\nreason=the result was not shown 66.000000000 s after the start\nverdict=FAIL\n"
        return [
            "observe.txt": observe,
            "suspension.txt#stopped_seen_at_ns=\(at(12.2) + 3)": "stopped_seen_at_ns=\(at(12.2 + stoppedAfter))",
        ]
    }

    @Test func aLateResultOfAConfirmedAutomaticMeasurementFails() throws {
        // Наблюдение без результата начато через 66,5 с после подтверждённой остановки.
        let outcome = try Self.evaluate(Self.automatic, Self.noResult(after: 66.55, stoppedAfter: 0.05))
        #expect(outcome.exitCode == 1, "\(outcome.output)")
        #expect(outcome.output.contains("FAIL"))
    }

    @Test func anObservationCountedFromTheSignalInsteadOfTheConfirmedStopIsNotCounted() throws {
        // Повторное финальное ревью: наблюдение отсчитывалось от отправки SIGSTOP
        // и кончалось раньше, чем опоздание от подтверждённой остановки могло
        // быть доказано. Отсчёт обязан совпадать с критерием FAIL.
        let outcome = try Self.evaluate(Self.automatic, Self.noResult(after: 66.55, stoppedAfter: 0.05, sinceSignal: true))
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(!outcome.output.contains(": FAIL"))
    }

    /// Граница доказанного FAIL: наблюдение без результата, начатое ровно через
    /// 66 с после подтверждённой остановки, опоздания не доказывает; на 1 нс позже — доказывает.
    @Test(arguments: [(UInt64(0), Int32(2)), (1, 1)])
    func theProvenFailureBeginsOneNanosecondAfterSixtySixSecondsFromTheConfirmedStop(extra: UInt64, code: Int32) throws {
        let stopped = Self.at(12.25)
        let start = stopped + 66_000_000_000 + extra
        let observe = "observation start_ns=\(start) end_ns=\(start + 10_000_000) content=incomplete icon=Wireproxy running, connection available\nmenu_complete=unreadable\nsince_ns=\(stopped)\nverdict=FAIL\n"
        let outcome = try Self.evaluate(
            Self.automatic, ["observe.txt": observe, "suspension.txt#stopped_seen_at_ns=\(Self.at(12.2) + 3)": "stopped_seen_at_ns=\(stopped)"])
        #expect(outcome.exitCode == code, "\(outcome.output)")
    }

    @Test func noResultAfterTheSignalButBeforeSixtySixSecondsAfterTheConfirmedStopIsNotCounted() throws {
        // Финальное ревью US2 (SC-004): 66,02 с после отправки SIGSTOP, но 65,97 с
        // после подтверждённой остановки — потеря могла наступить позже отправки.
        let outcome = try Self.evaluate(Self.automatic, Self.noResult(after: 66.02, stoppedAfter: 0.05))
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(outcome.output.contains("NOT COUNTED"))
        #expect(!outcome.output.contains(": FAIL"))
    }

    @Test(arguments: [manual, automatic])
    func aLateResultOfAMeasurementOfAnotherManagerIsNotCounted(script: String) throws {
        // Manager сменился: замер относится не к одному экземпляру, опоздание не доказано.
        let outcome = try Self.evaluate(
            script, ["observe.txt#verdict=PASS": "verdict=FAIL", "identity-after.txt": "pid=84179 pid_version=8 start=1796285099.000001\n"])
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(outcome.output.contains("NOT COUNTED"))
        #expect(!outcome.output.contains(": FAIL"))
    }

    static let unconfirmed: [[String: String?]] = [
        ["suspension.txt#resumed=confirmed": "resumed=unconfirmed"],
        ["suspension.txt#resumed_by=command": "resumed_by=deadline"],
        ["identity-after.txt": "pid=84179 pid_version=8 start=1796285099.000001\n"],
        ["observe.txt#verdict=PASS": "verdict=NOT_COUNTED"],
        ["observe.txt": ""],
        ["prepare.txt": nil],
    ]

    @Test(arguments: [manual, automatic], unconfirmed)
    func anUnconfirmedMeasurementIsNotCounted(script: String, change: [String: String?]) throws {
        let outcome = try Self.evaluate(script, change)
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(outcome.output.contains("NOT COUNTED"))
        #expect(!outcome.output.contains("PASS"))
    }

    @Test func anUnconfirmedResumptionIsReportedAsAWarning() throws {
        let outcome = try Self.evaluate(Self.manual, ["suspension.txt#resumed=confirmed": "resumed=unconfirmed"])
        #expect(outcome.output.contains("WARNING"))
        #expect(outcome.output.contains(" suspend --app-directory '"))
        #expect(outcome.output.contains("' --recover"))
    }

    /// Подсказка восстановления называет каталог приложения замера: иначе
    /// `--recover` взял бы каталог по умолчанию и мог бы возобновить другой
    /// экземпляр, а приостановленный оставить как есть.
    @Test(arguments: [manual, automatic])
    func theRecoveryHintNamesTheApplicationDirectoryOfTheMeasurement(script: String) throws {
        let outcome = try Self.evaluate(
            script, ["suspension.txt#resumed=confirmed": "resumed=unconfirmed"],
            environment: ["WPM_APP_DIRECTORY": "/tmp/wpm a/it's"])
        #expect(outcome.exitCode == 2)
        #expect(outcome.output.contains(" suspend --app-directory '/tmp/wpm a/it'\\''s' --recover"), "\(outcome.output)")
    }

    /// Относительный каталог становится абсолютным в момент замера: команду
    /// восстановления выполняют из другой рабочей папки.
    @Test(arguments: [manual, automatic])
    func aRelativeApplicationDirectoryIsResolvedWhenTheMeasurementStarts(script: String) throws {
        let outcome = try Self.evaluate(
            script, ["suspension.txt#resumed=confirmed": "resumed=unconfirmed"],
            environment: ["WPM_APP_DIRECTORY": "wpm rel/it's"])
        let absolute = FileManager.default.currentDirectoryPath + "/wpm rel/it'\\''s"
        #expect(outcome.output.contains(" suspend --app-directory '\(absolute)' --recover"), "\(outcome.output)")
    }

    /// Перевод строки в конце имени рабочей папки — часть пути: подстановка
    /// вывода команды отрезала бы его, и каталог оказался бы в соседней папке.
    @Test(arguments: [manual, automatic])
    func aTrailingNewlineOfTheWorkingDirectoryIsKept(script: String) throws {
        let parent = try TemporaryDirectory(prefix: "wpm-cwd")
        let working = parent.url.appendingPathComponent("measurement\n")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: false)
        let real = try #require(realpath(working.path, nil))
        defer { free(real) }
        let outcome = try withExtendedLifetime(parent) {
            try Self.evaluate(
                script, ["suspension.txt#resumed=confirmed": "resumed=unconfirmed"],
                environment: ["WPM_APP_DIRECTORY": "app"], workingDirectory: working.path)
        }
        #expect(String(cString: real).hasSuffix("/measurement\n"))
        #expect(outcome.output.contains(" suspend --app-directory '\(String(cString: real))/app' --recover"), "\(outcome.output)")
    }

    @Test(arguments: [manual, automatic])
    func aMeasurementWithoutAConfirmedSuspensionIsNotCounted(script: String) throws {
        let files = script == Self.manual ? Self.manualFiles : Self.automaticFiles
        let line = try #require(files["suspension.txt"]?.split(separator: "\n").first { $0.hasPrefix("suspended_at_ns=") })
        let outcome = try Self.evaluate(script, ["suspension.txt#\(line)": nil])
        #expect(outcome.exitCode == 2, "\(outcome.output)")
    }

    // MARK: - Автоматический замер: интервалы подготовки и худшая фаза

    /// Строка файла автоматического замера с отметкой — заменой на другой момент.
    static func moved(_ key: String, in file: String, to seconds: Double) throws -> [String: String?] {
        let line = try #require(automaticFiles[file]?.split(separator: "\n").first { $0.hasPrefix(key + "=") })
        return ["\(file)#\(line)": "\(key)=\(at(seconds))"]
    }

    /// Наблюдение, увидевшее смену значка, в другой момент (конец; начало — на 10 мс раньше).
    static func changed(at seconds: Double, verdict: String = "PASS") -> [String: String?] {
        let observe = "observation start_ns=\(at(seconds - 0.01)) end_ns=\(at(seconds)) content=complete icon=Wireproxy running, connection unavailable\nmenu_complete=yes\nsince_ns=\(at(12.2) + 3)\nelapsed_ns=\(at(seconds) - at(12.2) - 3)\nverdict=\(verdict)\n"
        return ["observe.txt": observe]
    }

    @Test func aResultWithinSixtySixSecondsOfThePreparatoryCheckPasses() throws {
        // 65,9 с от второго подготовительного нажатия.
        let outcome = try Self.evaluate(Self.automatic, Self.changed(at: 72))
        #expect(outcome.exitCode == 0, "\(outcome.output)")
    }

    @Test func aResultLaterThanSixtySixSecondsAfterThePreparatoryCheckButInTimeAfterTheLossIsNotCounted() throws {
        // 66,5 с от P, но 60,4 с от приостановки: худшая фаза не доказана, нарушение — тоже.
        let outcome = try Self.evaluate(Self.automatic, Self.changed(at: 72.6))
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(outcome.output.contains("NOT COUNTED"))
        #expect(!outcome.output.contains(": FAIL"))
    }

    @Test func aChangeOfTheIconBeforeThePeriodicCheckIsNotCounted() throws {
        // Значок сменился до P + 60 с: его сменила не плановая проверка.
        let outcome = try Self.evaluate(Self.automatic, Self.changed(at: 66.0))
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(outcome.output.contains("NOT COUNTED"))
    }

    static let automaticIntervals: [(String, String, Double)] = [
        // Второе нажатие раньше 6 с после первого: проверка первого могла идти.
        ("second_press_ns", "prepare.txt", 5.9),
        // Второе нажатие позже 55 с: плановая проверка могла прийти раньше.
        ("second_press_ns", "prepare.txt", 55.1),
        // Приостановка раньше 6 с после P: подготовительная проверка могла идти.
        ("suspended_at_ns", "suspension.txt", 12.0),
        // Приостановка позже 55 с после P.
        ("suspended_at_ns", "suspension.txt", 61.2),
        // Чтение «доступно» до конца подготовительной проверки либо после приостановки.
        ("available_read_ns", "prepare.txt", 12.0),
        ("available_read_ns", "prepare.txt", 12.3),
    ]

    @Test(arguments: automaticIntervals)
    func anAutomaticMeasurementOutsideThePlannedIntervalsIsNotCounted(key: String, file: String, seconds: Double) throws {
        let outcome = try Self.evaluate(Self.automatic, try Self.moved(key, in: file, to: seconds))
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(outcome.output.contains("NOT COUNTED"))
    }

    @Test func anAutomaticMeasurementWithoutTheAvailableReadingIsNotCounted() throws {
        let outcome = try Self.evaluate(Self.automatic, ["prepare.txt#available_read_ns=\(Self.at(12.15))": nil])
        #expect(outcome.exitCode == 2, "\(outcome.output)")
    }

    // MARK: - Ручной замер: интервалы подготовки

    static let manualIntervals: [[String: String?]] = [
        // Измеряемое нажатие раньше 6 с после подготовки.
        ["prepare.txt": "prepared_press_ns=\(at(1.1))\n"],
        // Измеряемое нажатие позже 55 с после подготовки.
        ["prepare.txt": "prepared_press_ns=\(at(-48.1))\n"],
        // Приостановка раньше 6 с после подготовки.
        ["suspension.txt#suspended_at_ns=\(at(6.6))": "suspended_at_ns=\(at(5.9))"],
        // Приостановка после измеряемого нажатия.
        ["suspension.txt#suspended_at_ns=\(at(6.6))": "suspended_at_ns=\(at(7.1))"],
    ]

    @Test(arguments: manualIntervals)
    func aManualMeasurementOutsideThePlannedIntervalsIsNotCounted(change: [String: String?]) throws {
        let outcome = try Self.evaluate(Self.manual, change)
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(outcome.output.contains("NOT COUNTED"))
    }

    @Test func aManualMeasurementWithoutAConfirmedPressIsNotCounted() throws {
        let outcome = try Self.evaluate(Self.manual, ["observe.txt#pressed=Check Now": nil])
        #expect(outcome.exitCode == 2)
    }

    @Test(arguments: ["menu_complete=no", "menu_complete=unreadable"])
    func anAutomaticMeasurementWithAnIncompleteMenuIsNotCounted(line: String) throws {
        let outcome = try Self.evaluate(Self.automatic, ["observe.txt#menu_complete=yes": line])
        #expect(outcome.exitCode == 2)
        #expect(outcome.output.contains("NOT COUNTED"))
    }

    @Test func anUnconfirmedSuspensionMakesALateResultNotCounted() throws {
        let outcome = try Self.evaluate(
            Self.manual, ["observe.txt#verdict=PASS": "verdict=FAIL", "suspension.txt#suspended_at_ns=\(Self.at(6.6))": nil])
        #expect(outcome.exitCode == 2)
    }

    // MARK: - Параметры wpm-measure icon

    @Test(arguments: [
        ["icon", "--pid", "1", "--press"],
        ["icon", "--pid", "1", "--menu", "--press", "Check Now"],
        ["icon", "--pid", "1", "--menu", "--wait", "Wireproxy stopped"],
        ["icon", "--pid", "1", "--expect", "Wireproxy stopped"],
        ["icon", "--pid", "1", "--press", "Check Now", "--expect"],
    ])
    func wrongCombinationsOfTheMenuParametersPrintTheUsage(arguments: [String]) throws {
        let outcome = try NetworkScriptsTests.measure(arguments)

        #expect(outcome.exitCode == 64)
        #expect(outcome.output.contains("--press"))
    }

    @Test(arguments: [["--press", "Check Now"], ["--press", "Check Now", "--expect", "Wireproxy stopped"], ["--menu"]])
    func theMenuOfAProcessWithoutAStatusItemIsNotTouched(parameters: [String]) throws {
        // У процесса теста значка нет: утилита сообщает причину и ничего не нажимает.
        let outcome = try NetworkScriptsTests.measure(["icon", "--pid", "\(getpid())"] + parameters)

        #expect(outcome.exitCode == 3)
        #expect(outcome.output.contains("result=not_readable"))
        #expect(!outcome.output.contains("pressed="))
        #expect(!outcome.output.contains("menu_item="))
    }
}
