import Foundation
import Testing
import TestSupport

/// Оценка сохранённых прогонов в `Scripts/measure.sh` (R-17): бюджеты, сравнение
/// с предыдущим замером и правило регрессии. Скрипт вызывается через внутренний
/// вход `--evaluate`: приложение не запускается, ничего не измеряется.
@Suite struct MeasureScriptTests {
    struct Run {
        var cpu: String
        var lifetimeMax: Int
        var sampledMax: Int
        var burstInterval = "none"
    }

    struct Evaluation {
        var exitCode: Int32
        var summary: [String: String]
        var output: String
    }

    static let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Scripts/measure.sh").path

    static func name(_ mode: String, _ profile: String?) -> String {
        "\(mode)-\(profile ?? "reproducible")"
    }

    /// Сохраняет прогоны в том виде, в каком их печатает `wpm-measure sample`.
    static func writeRuns(_ runs: [Run], mode: String, profile: String? = nil, stamp: String, in directory: URL) throws {
        for (index, run) in runs.enumerated() {
            let text = """
                model=TestMac1,1
                system=Version 27.0 (Build TEST)
                build=test-build
                pid=4242
                duration_s=120
                second,cpu_delta_ns,footprint_bytes
                1,0,\(run.sampledMax)
                cpu_average_percent=\(run.cpu)
                footprint_max_sampled_bytes=\(run.sampledMax)
                footprint_lifetime_max_bytes=\(run.lifetimeMax)
                burst_threshold_ns=2000000
                bursts=0
                burst_starts_s=
                burst_min_interval_s=\(run.burstInterval)

                """
            let file = directory.appendingPathComponent("\(name(mode, profile))-\(stamp)-run\(index + 1).txt")
            try Data(text.utf8).write(to: file)
        }
    }

    static func evaluate(mode: String, profile: String? = nil, stamp: String, in directory: URL) throws -> Evaluation {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script, "--evaluate", stamp, mode] + (profile.map { [$0] } ?? [])
        process.environment = ["PATH": "/usr/bin:/bin", "WPM_MEASURE_DIR": directory.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        var summary: [String: String] = [:]
        let file = directory.appendingPathComponent("\(name(mode, profile))-\(stamp)-summary.txt")
        for line in (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n") ?? [] {
            guard let separator = line.firstIndex(of: "=") else { continue }
            summary[String(line[..<separator])] = String(line[line.index(after: separator)...])
        }
        return Evaluation(exitCode: process.terminationStatus, summary: summary, output: output)
    }

    // MARK: - Короткая проверка quick: бюджеты и разница с предыдущим замером

    @Test func quickWithinBudgetsPasses() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-measure")
        try Self.writeRuns([Run(cpu: "0.100", lifetimeMax: 21_000_000, sampledMax: 20_000_000)], mode: "quick", stamp: "20260101-000000", in: directory.url)

        let result = try Self.evaluate(mode: "quick", stamp: "20260101-000000", in: directory.url)

        #expect(result.exitCode == 0)
        #expect(result.summary["runs"] == "1")
        #expect(result.summary["cpu_budget_percent"] == "0.5")
        #expect(result.summary["cpu_result"] == "PASS")
        #expect(result.summary["footprint_budget_bytes"] == "50000000")
        #expect(result.summary["footprint_result"] == "PASS")
        #expect(result.summary["comparison"] == "first measurement")
        #expect(result.summary["verdict"] == "PASS")
    }

    @Test func quickOverTheCPUBudgetFails() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-measure")
        try Self.writeRuns([Run(cpu: "0.600", lifetimeMax: 21_000_000, sampledMax: 20_000_000)], mode: "quick", stamp: "20260101-000000", in: directory.url)

        let result = try Self.evaluate(mode: "quick", stamp: "20260101-000000", in: directory.url)

        #expect(result.exitCode != 0)
        #expect(result.summary["cpu_result"] == "FAIL")
        #expect(result.summary["verdict"] == "FAIL")
    }

    @Test func quickOverTheFootprintBudgetFailsOrIsIndeterminate() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-measure")
        try Self.writeRuns([Run(cpu: "0.100", lifetimeMax: 60_000_000, sampledMax: 55_000_000)], mode: "quick", stamp: "20260101-000000", in: directory.url)
        let failed = try Self.evaluate(mode: "quick", stamp: "20260101-000000", in: directory.url)
        #expect(failed.exitCode != 0)
        #expect(failed.summary["footprint_result"] == "FAIL")
        #expect(failed.summary["verdict"] == "FAIL")

        // Счётчик ядра выше бюджета, ежесекундные значения — нет: в зачёт не идёт.
        let other = try TemporaryDirectory(prefix: "wpm-measure")
        try Self.writeRuns([Run(cpu: "0.100", lifetimeMax: 60_000_000, sampledMax: 40_000_000)], mode: "quick", stamp: "20260101-000000", in: other.url)
        let indeterminate = try Self.evaluate(mode: "quick", stamp: "20260101-000000", in: other.url)
        #expect(indeterminate.exitCode != 0)
        #expect(indeterminate.summary["footprint_result"] == "INDETERMINATE")
        #expect(indeterminate.summary["verdict"] == "INDETERMINATE")
    }

    /// Регрессия (ревью Polish №1, замечание 5): SC-006 засчитывается по
    /// утверждённой консервативной формуле — пик плюс вся очередь сокета,
    /// 4 194 304 байт, не больше 50 000 000 байт. Граница — 45 805 696 байт.
    @Test(arguments: [("closed", "reproducible"), ("closed", "acceptance"), ("quick", nil)] as [(String, String?)])
    func theFootprintVerdictIncludesTheSocketQueueMargin(mode: String, profile: String?) throws {
        let runs = mode == "quick" ? 1 : 3
        func verdict(peak: Int) throws -> [String: String] {
            let directory = try TemporaryDirectory(prefix: "wpm-measure")
            try Self.writeRuns(
                Array(repeating: Run(cpu: "0.100", lifetimeMax: peak, sampledMax: peak - 1_000_000), count: runs), mode: mode,
                profile: profile, stamp: "20260101-000000", in: directory.url)
            return try Self.evaluate(mode: mode, profile: profile, stamp: "20260101-000000", in: directory.url).summary
        }
        let atTheLimit = try verdict(peak: 45_805_696)
        #expect(atTheLimit["footprint_result"] == "PASS")
        #expect(atTheLimit["footprint_queue_margin_bytes"] == "4194304")
        #expect(atTheLimit["worst_footprint_with_queue_margin_bytes"] == "50000000")
        let overTheLimit = try verdict(peak: 45_805_697)
        #expect(overTheLimit["footprint_result"] != "PASS")
        #expect(overTheLimit["verdict"] != "PASS")
        let reviewed = try verdict(peak: 47_000_000)
        #expect(reviewed["footprint_result"] != "PASS")
        #expect(reviewed["verdict"] != "PASS")
    }

    @Test func quickShowsTheDifferenceWithoutDeclaringARegression() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-measure")
        try Self.writeRuns([Run(cpu: "0.100", lifetimeMax: 20_000_000, sampledMax: 19_000_000)], mode: "quick", stamp: "20260101-000000", in: directory.url)
        _ = try Self.evaluate(mode: "quick", stamp: "20260101-000000", in: directory.url)
        // Хуже предыдущего, но в пределах бюджетов.
        try Self.writeRuns([Run(cpu: "0.300", lifetimeMax: 30_000_000, sampledMax: 29_000_000)], mode: "quick", stamp: "20260102-000000", in: directory.url)

        let result = try Self.evaluate(mode: "quick", stamp: "20260102-000000", in: directory.url)

        let comparison = try #require(result.summary["comparison"])
        #expect(result.exitCode == 0)
        #expect(result.summary["verdict"] == "PASS")
        #expect(!comparison.contains("REGRESSION"))
        #expect(!result.output.contains("REGRESSION"))
        #expect(comparison.contains("cpu_average_percent +0.200"))
        #expect(comparison.contains("footprint_lifetime_max_bytes +10000000"))
        #expect(comparison.contains("quick-reproducible-20260101-000000-summary.txt"))
        #expect(comparison.contains("regression rule not applied"))

        // Та же разница — в строке промежуточного результата.
        let interim = try String(contentsOf: directory.url.appendingPathComponent("interim.md"), encoding: .utf8)
        let lastLine = try #require(interim.split(separator: "\n").last)
        #expect(lastLine.contains("PASS"))
        #expect(lastLine.contains("+0.200"))
        #expect(!interim.contains("REGRESSION"))
    }

    @Test func quickShowsAnImprovementAsANegativeDifference() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-measure")
        try Self.writeRuns([Run(cpu: "0.300", lifetimeMax: 30_000_000, sampledMax: 29_000_000)], mode: "quick", stamp: "20260101-000000", in: directory.url)
        _ = try Self.evaluate(mode: "quick", stamp: "20260101-000000", in: directory.url)
        try Self.writeRuns([Run(cpu: "0.250", lifetimeMax: 29_000_000, sampledMax: 28_000_000)], mode: "quick", stamp: "20260102-000000", in: directory.url)

        let result = try Self.evaluate(mode: "quick", stamp: "20260102-000000", in: directory.url)

        let comparison = try #require(result.summary["comparison"])
        #expect(comparison.contains("cpu_average_percent -0.050"))
        #expect(comparison.contains("footprint_lifetime_max_bytes -1000000"))
        #expect(result.summary["verdict"] == "PASS")
    }

    // MARK: - Полная серия из трёх прогонов: правило регрессии по разбросу

    static let baseline = [
        Run(cpu: "0.100", lifetimeMax: 20_000_000, sampledMax: 19_000_000),
        Run(cpu: "0.110", lifetimeMax: 20_500_000, sampledMax: 19_500_000),
        Run(cpu: "0.120", lifetimeMax: 21_000_000, sampledMax: 20_000_000),
    ]

    @Test func fullSeriesWorseThanThePreviousSpreadIsARegression() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-measure")
        try Self.writeRuns(Self.baseline, mode: "closed", profile: "reproducible", stamp: "20260101-000000", in: directory.url)
        let first = try Self.evaluate(mode: "closed", profile: "reproducible", stamp: "20260101-000000", in: directory.url)
        #expect(first.summary["verdict"] == "PASS")
        #expect(first.summary["worst_cpu_average_percent"] == "0.120")
        #expect(first.summary["spread_cpu_average_percent"] == "0.020")

        // Худший результат 0,200 больше 0,120 + 0,020.
        let worse = [
            Run(cpu: "0.150", lifetimeMax: 20_000_000, sampledMax: 19_000_000),
            Run(cpu: "0.200", lifetimeMax: 20_500_000, sampledMax: 19_500_000),
            Run(cpu: "0.180", lifetimeMax: 21_000_000, sampledMax: 20_000_000),
        ]
        try Self.writeRuns(worse, mode: "closed", profile: "reproducible", stamp: "20260102-000000", in: directory.url)
        let result = try Self.evaluate(mode: "closed", profile: "reproducible", stamp: "20260102-000000", in: directory.url)

        #expect(result.exitCode != 0)
        #expect(result.summary["cpu_result"] == "PASS")
        #expect(result.summary["comparison"]?.hasPrefix("REGRESSION") == true)
        #expect(result.summary["comparison"]?.contains("cpu_average_percent +0.080") == true)
        #expect(result.summary["verdict"] == "REGRESSION")
    }

    @Test func fullSeriesWithinThePreviousSpreadIsNotARegression() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-measure")
        try Self.writeRuns(Self.baseline, mode: "closed", profile: "reproducible", stamp: "20260101-000000", in: directory.url)
        _ = try Self.evaluate(mode: "closed", profile: "reproducible", stamp: "20260101-000000", in: directory.url)
        // Худший результат 0,135 не больше 0,140; память 21,5 МБ не больше 21 + 1 МБ.
        let similar = [
            Run(cpu: "0.135", lifetimeMax: 21_500_000, sampledMax: 20_000_000),
            Run(cpu: "0.110", lifetimeMax: 20_500_000, sampledMax: 19_500_000),
            Run(cpu: "0.100", lifetimeMax: 20_000_000, sampledMax: 19_000_000),
        ]
        try Self.writeRuns(similar, mode: "closed", profile: "reproducible", stamp: "20260102-000000", in: directory.url)

        let result = try Self.evaluate(mode: "closed", profile: "reproducible", stamp: "20260102-000000", in: directory.url)

        #expect(result.exitCode == 0)
        #expect(result.summary["comparison"]?.hasPrefix("no regression") == true)
        #expect(result.summary["verdict"] == "PASS")
    }

    @Test func regressionRuleIsNotAppliedAgainstAnIncompletePreviousSeries() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-measure")
        // Предыдущий сохранённый замер — один прогон, разброса у него нет.
        let previous = """
            mode=closed
            profile=reproducible
            runs=1
            worst_cpu_average_percent=0.100
            spread_cpu_average_percent=0.000
            worst_footprint_lifetime_max_bytes=20000000
            spread_footprint_lifetime_max_bytes=0
            verdict=PASS

            """
        try Data(previous.utf8).write(to: directory.url.appendingPathComponent("closed-reproducible-20260101-000000-summary.txt"))
        try Self.writeRuns(Self.baseline, mode: "closed", profile: "reproducible", stamp: "20260102-000000", in: directory.url)

        let result = try Self.evaluate(mode: "closed", profile: "reproducible", stamp: "20260102-000000", in: directory.url)

        let comparison = try #require(result.summary["comparison"])
        #expect(result.exitCode == 0)
        #expect(!comparison.contains("REGRESSION"))
        #expect(comparison.contains("cpu_average_percent +0.020"))
        #expect(comparison.contains("regression rule not applied"))
        #expect(result.summary["verdict"] == "PASS")
    }

    // MARK: - Поток вывода flood

    @Test func floodReportSaysMenuResponsivenessIsNotVerified() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-measure")
        try Self.writeRuns(Self.baseline, mode: "flood", stamp: "20260101-000000", in: directory.url)

        let result = try Self.evaluate(mode: "flood", stamp: "20260101-000000", in: directory.url)

        let note = try #require(result.summary["menu_responsiveness"])
        #expect(note.hasPrefix("NOT VERIFIED"))
        #expect(note.contains("T152"))
        #expect(result.output.contains("menu_responsiveness=NOT VERIFIED"))
        // Замер записан для сведения: положительного итога у него нет.
        #expect(result.summary["verdict"] != "PASS")
        #expect(result.summary["cpu_result"] == "not checked")
        #expect(result.exitCode == 0)
    }

    @Test func otherModesDoNotCarryTheFloodNote() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-measure")
        try Self.writeRuns(Self.baseline, mode: "open", profile: "acceptance", stamp: "20260101-000000", in: directory.url)

        let result = try Self.evaluate(mode: "open", profile: "acceptance", stamp: "20260101-000000", in: directory.url)

        #expect(result.summary["menu_responsiveness"] == nil)
        #expect(result.summary["cpu_budget_percent"] == "3")
        #expect(result.summary["verdict"] == "PASS")
    }
}
