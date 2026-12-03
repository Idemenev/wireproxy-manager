import Foundation
import Testing
import TestSupport

/// Скрипты проверок сети на собранном приложении (quickstart.md, R-12) и
/// подкоманда чтения значка `wpm-measure icon`. Проверяется оценка уже
/// сохранённых наблюдений и поведение при недоступном чтении: приложение не
/// запускается, сигналы не отправляются, наблюдение за сетью не идёт.
@Suite struct NetworkScriptsTests {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    struct Outcome {
        var exitCode: Int32
        var output: String
    }

    static func run(_ executable: String, _ arguments: [String]) throws -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return Outcome(exitCode: process.terminationStatus, output: output)
    }

    static func script(_ name: String, _ arguments: [String]) throws -> Outcome {
        try run("/bin/bash", [root.appendingPathComponent("Scripts/\(name)").path] + arguments)
    }

    // MARK: - Scripts/watch-network.sh

    /// Запуск с дополнительными переменными окружения.
    static func run(_ executable: String, _ arguments: [String], environment: [String: String]) throws -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin"].merging(environment) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return Outcome(exitCode: process.terminationStatus, output: output)
    }

    /// Скрипт с уже собранной утилитой замеров: тесты её не пересобирают.
    static func watch(_ arguments: [String], environment: [String: String] = [:]) throws -> Outcome {
        try run(
            "/bin/bash", [root.appendingPathComponent("Scripts/watch-network.sh").path] + arguments,
            environment: ["WPM_MEASURE": try FakeWireproxyInstallation.builtProductURL(named: "wpm-measure").path].merging(environment) { $1 })
    }

    static let success = "all traffic of the application is on loopback"
    static let identity = "pid=4242 pid_version=7 start=1796285055.297761"

    /// Сохранённое наблюдение: вывод сборщиков, их состояние и экземпляр до и после.
    static func evaluate(external: String, all: String? = nil) throws -> Outcome {
        let directory = try TemporaryDirectory(prefix: "wpm-network")
        let traffic = NetworkVerdictTests.text(NetworkVerdictTests.loopbackTraffic)
        for (name, text) in [("all", all ?? traffic), ("loopback", traffic), ("external", external)] {
            try Data(text.utf8).write(to: directory.url.appendingPathComponent("\(name).csv"))
            try Data("0 1000000000 11000000000\n".utf8).write(to: directory.url.appendingPathComponent("\(name).status"))
        }
        for name in ["identity-before.txt", "identity-after.txt"] {
            try Data((identity + "\n").utf8).write(to: directory.url.appendingPathComponent(name))
        }
        return try withExtendedLifetime(directory) { try watch(["--evaluate", directory.url.path, "4242", "6", "10"]) }
    }

    @Test func aSavedObservationOfLoopbackTrafficPasses() throws {
        let outcome = try Self.evaluate(external: NetworkVerdictTests.text(NetworkVerdictTests.silent))

        #expect(outcome.exitCode == 0)
        #expect(outcome.output.contains(Self.success))
        #expect(outcome.output.contains("all_interfaces_delta=400 150"))
        #expect(outcome.output.contains("loopback_delta=400 150"))
    }

    @Test(arguments: ["", "truncated"])
    func anEmptyOrTruncatedExternalCollectorIsNotCounted(external: String) throws {
        // Пустой вывод внешнего сборщика — не нулевой внешний обмен.
        let text = external.isEmpty ? "" : NetworkVerdictTests.text(Array(NetworkVerdictTests.silent.prefix(4)))
        let outcome = try Self.evaluate(external: text)

        #expect(outcome.exitCode == 2)
        #expect(outcome.output.contains("NOT COUNTED"))
        #expect(!outcome.output.contains(Self.success))
    }

    @Test func aSavedObservationWithATruncatedLastLineIsNotCounted() throws {
        // Коды сборщиков — 0, последняя строка `all.csv` оборвана после `bytes_out`.
        let outcome = try Self.evaluate(external: NetworkVerdictTests.text(NetworkVerdictTests.silent), all: NetworkVerdictTests.truncatedLastLine)
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(!outcome.output.contains(Self.success))
    }

    @Test func aSavedObservationWithATruncatedExternalHeaderIsNotCounted() throws {
        // Сценарий повторного ревью: последний заголовок внешнего сборщика оборван после `bytes_out`.
        let outcome = try Self.evaluate(external: NetworkVerdictTests.externalWithTruncatedHeader)
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(!outcome.output.contains(Self.success))
    }

    /// Подставной `nettop`: выборки с обменом по loopback, режим порчи — из окружения.
    static let fakeNettop = #"""
        #!/bin/bash
        # Аргументы: -P -p <PID> [-t <тип>] -L <выборки> -s 1 -x -n
        kind=all; samples=0; pid=0
        while [ $# -gt 0 ]; do
            case "$1" in
                -t) kind="$2"; shift ;;
                -L) samples="$2"; shift ;;
                -p) pid="$2"; shift ;;
            esac
            shift
        done
        if [ "$FAKE_NETTOP_MODE" = "fail-$kind" ]; then echo "nettop [-n][-m <route | tcp | udp>]"; exit 64; fi
        if [ "$FAKE_NETTOP_MODE" = "truncate-$kind" ]; then samples=$((samples / 2)); fi
        # Выборка — раз в секунду по настоящим часам, как у nettop.
        start=$(perl -MTime::HiRes=time -e 'printf "%.6f", time')
        for ((i = 0; i < samples; i++)); do
            perl -MTime::HiRes=time,sleep -e '$d = $ARGV[0] + $ARGV[1] - time; sleep($d) if $d > 0' "$start" "$i"
            echo "time,,interface,state,bytes_in,bytes_out,rx_dupe,rx_ooo,re-tx,rtt_avg,rcvsize,tx_win,tc_class,tc_mgt,cc_algo,P,C,R,W,arch,"
            [ "$kind" = external ] && continue
            [ "$i" -lt 1 ] && continue
            value=100
            [ "$i" -ge 3 ] && value=300
            [ "$FAKE_NETTOP_MODE" = "corrupt-$kind" ] && [ "$i" -eq 3 ] && value=1x0
            moment=$(perl -MTime::HiRes=time -MPOSIX=strftime -e '$t = time; printf "%s.%06d", strftime("%H:%M:%S", localtime $t), ($t - int $t) * 1e6')
            echo "$moment,WireproxyManager.$pid,,,$value,$value,0,0,0,,,,,,,,,,,,"
        done
        exit 0
        """#

    static func collect(mode: String) throws -> Outcome {
        let directory = try TemporaryDirectory(prefix: "wpm-nettop")
        let nettop = directory.url.appendingPathComponent("nettop")
        try Data(Self.fakeNettop.utf8).write(to: nettop)
        chmod(nettop.path, 0o755)
        // Наблюдаемый процесс — сам процесс тестов: экземпляр до и после один и тот же.
        return try withExtendedLifetime(directory) {
            // Две секунды и запас в четыре выборки: обмен между второй и третьей
            // выборками, общий тихий интервал — с первой по четвёртую, три секунды.
            try watch(["--pid", "\(getpid())", "2"], environment: ["WPM_NETTOP": nettop.path, "FAKE_NETTOP_MODE": mode, "WPM_NETWORK_MARGIN": "4"])
        }
    }

    @Test func completeCollectorsPass() throws {
        let outcome = try Self.collect(mode: "ok")
        #expect(outcome.exitCode == 0, "\(outcome.output)")
        #expect(outcome.output.contains(Self.success))
    }

    @Test(arguments: ["fail-external", "fail-all", "truncate-external", "truncate-loopback", "corrupt-loopback"])
    func aDefectiveCollectorIsNotCounted(mode: String) throws {
        let outcome = try Self.collect(mode: mode)
        #expect(outcome.exitCode == 2, "\(outcome.output)")
        #expect(outcome.output.contains("NOT COUNTED"))
        #expect(!outcome.output.contains(Self.success))
    }

    // MARK: - wpm-measure icon

    static func measure(_ arguments: [String]) throws -> Outcome {
        try run(try FakeWireproxyInstallation.builtProductURL(named: "wpm-measure").path, arguments)
    }

    @Test func iconOfAProcessWithoutAStatusItemIsReportedAsNotReadable() throws {
        // У процесса теста значка строки меню нет. Итог один и тот же, есть у
        // запускающей программы разрешение средств доступности или нет.
        let outcome = try Self.measure(["icon", "--pid", "\(getpid())"])

        #expect(outcome.exitCode == 3)
        #expect(outcome.output.contains("pid=\(getpid())"))
        #expect(outcome.output.contains("accessibility_trusted="))
        #expect(outcome.output.contains("result=not_readable"))
        #expect(outcome.output.contains("reason="))
    }

    @Test func waitingForAnIconThatCannotBeReadEndsAtOnce() throws {
        let started = Date()
        let outcome = try Self.measure(["icon", "--pid", "\(getpid())", "--wait", "Wireproxy running, connection unavailable", "--timeout", "30"])

        #expect(outcome.exitCode == 3)
        #expect(outcome.output.contains("result=not_readable"))
        #expect(Date().timeIntervalSince(started) < 10)
    }

    @Test(arguments: [["icon"], ["icon", "--pid", "abc"], ["icon", "--pid", "1", "--timeout", "0"], ["unknown"]])
    func wrongArgumentsPrintTheUsage(arguments: [String]) throws {
        let outcome = try Self.measure(arguments)
        #expect(outcome.exitCode == 64)
        #expect(outcome.output.contains("wpm-measure icon --pid"))
    }
}
