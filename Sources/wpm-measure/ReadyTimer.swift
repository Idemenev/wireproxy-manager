import ApplicationServices
import Foundation
import WireproxyCore
import WireproxySystem

/// Готовность после запуска (SC-008, R-17, T144):
///
///   wpm-measure ready <путь к .app> [--runs <число>] [--timeout <секунды>]
///
/// Запускает приложение `runs` раз подряд (по умолчанию 10) и для каждого
/// запуска измеряет время от старта процесса до появления его значка в
/// строке меню. Значок ищется тем же способом, что у `wpm-measure icon`: в
/// дереве средств доступности по PID владельца (IconSearch), поэтому значок
/// прежнего экземпляра в зачёт не идёт. Метод согласован владельцем проекта
/// вместо списка окон системы из R-17: на macOS 27 значки рисует
/// `MenuBarAgent`.
///
/// Приложение запускается напрямую, без LaunchServices; отсчёт — по
/// монотонным часам от момента непосредственно перед запуском, то есть с
/// запасом. Значок засчитывается, только если после его чтения токен того же
/// экземпляра подтверждён. Шаг опроса — 20 мс: точность замера ограничена им
/// и временем запроса средств доступности. После замера
/// экземпляр завершается `SIGKILL` по audit token, зафиксированному сразу
/// после запуска; следующий запуск — только когда прежнего экземпляра и его
/// значка нет. Сигнала по PID нет.
///
/// Перед замером приложения из этого бандла не должно быть запущено, а
/// управляемый процесс — остановлен (quickstart.md, «Измерения»). Нужно
/// разрешение средств доступности для программы, запускающей утилиту.
/// Печатает `run=<номер> ready_s=<секунды>`, `worst_s=`, `result=PASS|FAIL|NOT COUNTED`.
/// Код: 0 — PASS, 1 — FAIL, 2 — замер не начат, 3 — NOT COUNTED.
package enum ReadyTimer {
    static let usage = "wpm-measure ready <path to .app> [--runs <count>] [--timeout <seconds>]"
    /// Порог SC-008.
    package static let budget = 2.0
    static let defaultRuns = 10
    static let pollInterval: UInt32 = 20_000

    package enum Result: String, Sendable, Equatable {
        case pass = "PASS"
        case fail = "FAIL"
        case notCounted = "NOT COUNTED"
    }

    /// Вердикт по замерам: значение — секунды до значка либо `nil`, если значок
    /// не появился за срок ожидания. PASS — все `runs` замеров есть и худший не
    /// больше порога; FAIL — хотя бы один запуск не уложился в порог либо значок
    /// не появился; NOT COUNTED — замеров меньше, чем запусков.
    package static func verdict(_ readings: [Double?], runs: Int, budget: Double = budget) -> (worst: Double?, result: Result) {
        let measured = readings.compactMap { $0 }
        let worst = measured.max()
        if readings.contains(where: { $0 == nil }) || measured.contains(where: { $0 > budget }) { return (worst, .fail) }
        guard runs > 0, readings.count == runs else { return (worst, .notCounted) }
        return (worst, .pass)
    }

    /// Замер одного запуска в секундах: от монотонной отметки непосредственно
    /// перед запуском до наблюдения значка. Отметка берётся до старта процесса,
    /// поэтому замер — консервативная оценка (не меньше времени от старта).
    /// `nil` — наблюдение не подтверждено токеном того же экземпляра либо
    /// отметки идут в обратном порядке.
    package static func reading(launchedAt: UInt64, observedAt: UInt64, sameInstance: Bool) -> Double? {
        guard sameInstance, observedAt >= launchedAt else { return nil }
        return Double(observedAt - launchedAt) / 1_000_000_000
    }

    /// Наибольший срок ожидания значка: с ним конечная отметка в наносекундах представима.
    static let timeoutLimit = 3600.0

    /// Срок ожидания значка из аргумента, по умолчанию 10 секунд. Проверяется
    /// до запуска приложения: конечный, больше нуля и не больше часа — тогда
    /// конечная отметка `launchedAt + timeout` представима в `UInt64`.
    package static func parsedTimeout(_ text: String?) -> Double? {
        guard let value = text.map({ Double($0) }) ?? 10, value.isFinite, value > 0, value <= timeoutLimit else { return nil }
        return value
    }

    static func run(_ arguments: [String]) -> Int32? {
        guard arguments.count >= 2, arguments[1].hasSuffix(".app") else { return nil }
        let bundle = URL(fileURLWithPath: arguments[1])
        let runs = value(of: "--runs", in: arguments).map { Int($0) } ?? defaultRuns
        let timeout = parsedTimeout(value(of: "--timeout", in: arguments))
        guard let runs, runs > 0, let timeout else { return nil }
        guard let executable = Bundle(url: bundle)?.executableURL else {
            print("result=NOT COUNTED reason=no executable in \(bundle.path)")
            return 2
        }
        guard AXIsProcessTrusted() else {
            print("result=NOT COUNTED reason=accessibility access is not granted to the launching program")
            return 3
        }
        let inspector = SystemProcessInspector()
        guard let path = SystemProcessInspector.canonicalPath(of: executable.path),
            case .success(let running) = inspector.processIDs(executablePath: path)
        else {
            print("result=NOT COUNTED reason=running copies of the application cannot be listed")
            return 2
        }
        guard running.isEmpty else {
            print("result=NOT COUNTED reason=the application is already running: quit it first")
            return 2
        }

        print("model=\(Sampler.machineModel())")
        print("system=\(Sampler.systemVersion())")
        print("application=\(bundle.path)")
        var readings: [Double?] = []
        for index in 1...runs {
            guard let reading = measure(executable, timeout: timeout) else {
                print("run=\(index) result=NOT COUNTED reason=the launched instance could not be identified or ended")
                break
            }
            readings.append(reading)
            print("run=\(index) ready_s=\(reading.map { String(format: "%.3f", $0) } ?? "none")")
        }
        let verdict = verdict(readings, runs: runs)
        print("budget_s=\(String(format: "%.1f", budget))")
        print("worst_s=\(verdict.worst.map { String(format: "%.3f", $0) } ?? "none")")
        print("result=\(verdict.result.rawValue)")
        switch verdict.result {
        case .pass: return 0
        case .fail: return 1
        case .notCounted: return 3
        }
    }

    /// Один запуск: секунды до значка, `.some(nil)` — значок не появился за
    /// срок; `nil` — экземпляр не удалось опознать либо завершить.
    static func measure(_ executable: URL, timeout: Double) -> Double?? {
        let process = Process()
        process.executableURL = executable
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Монотонная отметка — непосредственно перед запуском.
        let launchedAt = ProcessWatch.now()
        guard (try? process.run()) != nil else { return nil }
        let pid = process.processIdentifier
        // Токен — сразу после запуска: дочерний процесс жив.
        guard let identity = ProcessWatch.identity(pid: pid) else { return nil }
        var reading: Double?
        let waitUntil = launchedAt + UInt64(timeout * 1_000_000_000)
        while true {
            if IconWatch.hosted(pid: pid) != nil || { if case .description = IconWatch.read(pid: pid) { true } else { false } }() {
                let observedAt = ProcessWatch.now()
                // Значок принадлежит тому же экземпляру: токен по PID после чтения прежний.
                let sameInstance = ProcessWatch.state(of: identity.token) != .gone
                guard let value = Self.reading(launchedAt: launchedAt, observedAt: observedAt, sameInstance: sameInstance) else {
                    _ = ProcessWatch.send(SIGKILL, to: identity.token)
                    return nil
                }
                reading = value
                break
            }
            if ProcessWatch.now() > waitUntil { break }
            usleep(pollInterval)
        }
        // Завершение по токену запуска; затем ждать, пока не станет экземпляра и его значка.
        _ = ProcessWatch.send(SIGKILL, to: identity.token)
        let gone = ProcessWatch.awaitState(.gone, of: identity.token, timeout: 5_000_000_000)
        guard gone.state == .gone else { return nil }
        process.waitUntilExit()
        let deadline = Date().addingTimeInterval(5)
        while IconWatch.hosted(pid: pid) != nil, Date() < deadline { usleep(pollInterval) }
        return .some(reading)
    }
}
