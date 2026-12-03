import Foundation

/// Вердикт по наблюдению `nettop` за обменом приложения (P1.7; SC-011,
/// SC-014; quickstart.md, «Проверка отсутствия прямых соединений и DNS-утечек»).
package enum NetworkVerdict {
    package enum Verdict: Sendable, Equatable {
        case pass
        case fail(String)
        case notCounted(String)
    }

    /// Один сборщик `nettop`: его вывод, код завершения и монотонные моменты запуска и конца.
    package struct Collector: Sendable, Equatable {
        package var text: String
        package var exitCode: Int32
        package var startedAt: UInt64
        package var endedAt: UInt64

        package init(text: String, exitCode: Int32 = 0, startedAt: UInt64 = 0, endedAt: UInt64 = 0) {
            self.text = text
            self.exitCode = exitCode
            self.startedAt = startedAt
            self.endedAt = endedAt
        }
    }

    package struct Input: Sendable, Equatable {
        package var all: Collector
        package var loopback: Collector
        package var external: Collector
        package var pid: Int32
        /// Сколько секунд наблюдения должно быть подтверждено.
        package var seconds: Int
        /// Сколько выборок запрошено у каждого сборщика.
        package var samples: Int
        package var identityBefore: String
        package var identityAfter: String

        package init(
            all: Collector, loopback: Collector, external: Collector, pid: Int32, seconds: Int, samples: Int, identityBefore: String,
            identityAfter: String
        ) {
            self.all = all
            self.loopback = loopback
            self.external = external
            self.pid = pid
            self.seconds = seconds
            self.samples = samples
            self.identityBefore = identityBefore
            self.identityAfter = identityAfter
        }
    }

    /// Заголовок выборки `nettop -P … -x -n`.
    static let header = "time,,interface,state,bytes_in,bytes_out,rx_dupe,rx_ooo,re-tx,rtt_avg,rcvsize,tx_win,tc_class,tc_mgt,cc_algo,P,C,R,W,arch,"
    /// Наибольшее расхождение моментов выборок двух сборщиков на тихой границе.
    static let skewLimit = 0.5
    /// Наибольшее расхождение моментов запуска сборщиков, наносекунды.
    static let startLimit: UInt64 = 500_000_000
    /// Допустимый шаг между выборками одного сборщика, секунды: выборка — раз в секунду.
    static let stepRange = 0.9...1.1

    /// Строка процесса в одной выборке: момент (секунды суток), накопительные
    /// счётчики и монотонная отметка поступления строки, если вывод с отметками.
    struct Row: Equatable {
        var time: Double
        var received: Int
        var sent: Int
        var monotonic: UInt64? = nil
    }

    /// Разбор вывода сборщика: по элементу на выборку; `nil` — строки процесса нет.
    /// `stamped` — у каждой строки впереди монотонная отметка `wpm-measure stamp`.
    /// Ошибка разбора — причина, по которой наблюдение не засчитывается.
    static func samples(_ text: String, pid: Int32, name: String, stamped: Bool = false) -> Result<[Row?], Refusal> {
        var result: [Row?] = []
        let suffix = ".\(pid)"
        // Вывод через псевдотерминал: «\r\n» — один знак Swift, поэтому возвраты каретки убираются до разбиения.
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "")
        // Вывод, оборванный на середине строки, неполон, даже если начало строки похоже на целую.
        guard normalized.isEmpty || normalized.hasSuffix("\n") else { return .failure(Refusal("\(name): the output ends with an incomplete line")) }
        // Число полей строки процесса — как в заголовке выборки.
        var columns = 0
        for raw in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = Substring(raw)
            if line.isEmpty { continue }
            var stamp: UInt64?
            if stamped {
                guard let space = line.firstIndex(of: " "), let value = UInt64(line[..<space]) else {
                    return .failure(Refusal("\(name): a line without a monotonic stamp"))
                }
                stamp = value
                line = line[line.index(after: space)...]
            }
            // Служебные знаки псевдотерминала в начале строки.
            // Эхо конца ввода псевдотерминала — «^D» и два возврата — перед первой строкой.
            if line.hasPrefix("^D\u{8}\u{8}") { line = line.dropFirst(4) }
            while let first = line.unicodeScalars.first, first.value < 32 { line = line.dropFirst() }
            if line.isEmpty { continue }
            // Заголовок выборки — только целиком, как его печатает `nettop -x`:
            // оборванный или иной заголовок — повреждённый вывод.
            if line.hasPrefix("time,") {
                guard line == header else { return .failure(Refusal("\(name): unexpected header: \(line.prefix(80))")) }
                columns = line.split(separator: ",", omittingEmptySubsequences: false).count
                result.append(nil)
                continue
            }
            guard !result.isEmpty else { return .failure(Refusal("\(name): output does not start with a sample")) }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count == columns, fields[1].hasSuffix(suffix), fields[1].count > suffix.count,
                let received = Int(fields[4]), let sent = Int(fields[5]), received >= 0, sent >= 0, let time = secondsOfDay(fields[0])
            else { return .failure(Refusal("\(name): unexpected line: \(line.prefix(80))")) }
            guard result[result.count - 1] == nil else { return .failure(Refusal("\(name): two lines of the process in one sample")) }
            result[result.count - 1] = Row(time: time, received: received, sent: sent, monotonic: stamp)
        }
        return .success(result)
    }

    static func secondsOfDay(_ text: Substring) -> Double? {
        let parts = text.split(separator: ":")
        guard parts.count == 3, let hours = Double(parts[0]), let minutes = Double(parts[1]), let seconds = Double(parts[2]) else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }

    package struct Refusal: Error, Equatable {
        var reason: String
        init(_ reason: String) { self.reason = reason }
    }

    /// Шаг между моментами двух выборок с учётом перехода через полночь.
    static func step(from earlier: Double, to later: Double) -> Double {
        let difference = later - earlier
        return difference < -43_200 ? difference + 86_400 : difference
    }

    /// Проверки одного сборщика: код, полнота выборок, строки не пропадают,
    /// счётчики не убывают, выборки идут раз в секунду.
    static func checked(_ collector: Collector, _ name: String, input: Input) -> Result<[Row?], Refusal> {
        guard collector.exitCode == 0 else { return .failure(Refusal("\(name): nettop ended with code \(collector.exitCode)")) }
        let parsed: [Row?]
        switch samples(collector.text, pid: input.pid, name: name, stamped: true) {
        case .success(let value): parsed = value
        case .failure(let refusal): return .failure(refusal)
        }
        guard parsed.count == input.samples else {
            return .failure(Refusal("\(name): \(parsed.count) samples instead of \(input.samples)"))
        }
        var previous: Row?
        for sample in parsed {
            guard let row = sample else {
                if previous != nil { return .failure(Refusal("\(name): the line of the process disappeared")) }
                continue
            }
            // Строка получена, пока сборщик работал, и не раньше предыдущей.
            guard let stamp = row.monotonic, stamp >= collector.startedAt, stamp <= collector.endedAt,
                stamp >= previous?.monotonic ?? 0
            else { return .failure(Refusal("\(name): a monotonic stamp outside the run of the collector")) }
            if let previous {
                guard row.received >= previous.received, row.sent >= previous.sent else {
                    return .failure(Refusal("\(name): a counter decreased"))
                }
                guard stepRange.contains(step(from: previous.time, to: row.time)) else {
                    return .failure(Refusal("\(name): samples are not one second apart; the wall clock may have changed"))
                }
            }
            previous = row
        }
        return .success(parsed)
    }

    /// Вердикт. PASS — только когда приращения без отбора и по loopback
    /// совпали за подтверждённый общий интервал не короче требуемого;
    /// отсутствие строк доказательством отсутствия обмена не считается.
    package static func evaluate(_ input: Input) -> Verdict {
        evaluateWithDetails(input).verdict
    }

    package static func evaluateWithDetails(_ input: Input) -> (verdict: Verdict, details: [String]) {
        guard !input.identityBefore.isEmpty, input.identityBefore == input.identityAfter else {
            return (.notCounted("the application process before and after the observation is not the same instance"), [])
        }
        let collectors = [input.all, input.loopback, input.external]
        let starts = collectors.map(\.startedAt)
        // swift-format-ignore: NeverForceUnwrap
        guard starts.max()! - starts.min()! <= startLimit else {
            return (.notCounted("the collectors did not start together"), [])
        }
        // Внешний обмен, увиденный исправным внешним сборщиком, — улика сама по себе.
        if case .success(let external) = checked(input.external, "external", input: input),
            external.contains(where: { ($0?.received ?? 0) + ($0?.sent ?? 0) > 0 })
        {
            return (.fail("traffic of the application on external interfaces was observed"), [])
        }
        var parsed: [[Row?]] = []
        for (collector, name) in zip(collectors, ["all", "loopback", "external"]) {
            switch checked(collector, name, input: input) {
            case .success(let value): parsed.append(value)
            case .failure(let refusal): return (.notCounted(refusal.reason), [])
            }
        }
        let (all, loopback) = (parsed[0], parsed[1])
        func value(_ sample: Row?) -> (Int, Int) { (sample?.received ?? 0, sample?.sent ?? 0) }
        // Граница — только выборка, у которой у обоих сборщиков есть строка с моментом.
        func aligned(_ index: Int) -> Bool {
            guard let first = all[index], let second = loopback[index] else { return false }
            return abs(step(from: first.time, to: second.time)) <= skewLimit
        }
        // Тихая граница: оба сборщика не менялись между выборками k и k+1, а их моменты близки.
        let quiet = (0..<(input.samples - 1)).filter { index in
            value(all[index]) == value(all[index + 1]) && value(loopback[index]) == value(loopback[index + 1]) && aligned(index)
                && aligned(index + 1)
        }
        // Длительность — по моментам выборок, а не по их числу, и общая для
        // обоих сборщиков: от более поздней начальной границы до более ранней
        // конечной. Считается дважды — по настенным часам `nettop` и по
        // монотонным отметкам поступления строк; засчитывается меньшая: перевод
        // настенных часов в пределах допуска шага её не удлиняет.
        guard let first = quiet.first, let last = quiet.last, let allStart = all[first], let allEnd = all[last],
            let loopbackStart = loopback[first], let loopbackEnd = loopback[last]
        else { return (.notCounted("no common quiet interval of \(input.seconds) s was confirmed"), []) }
        let wallDuration = min(step(from: allStart.time, to: allEnd.time), step(from: allStart.time, to: loopbackEnd.time))
            - max(0, step(from: allStart.time, to: loopbackStart.time))
        // Отметки есть у каждой строки: это проверено в `checked`.
        // swift-format-ignore: NeverForceUnwrap
        let monotonicEnd = min(allEnd.monotonic!, loopbackEnd.monotonic!)
        // swift-format-ignore: NeverForceUnwrap
        let monotonicStart = max(allStart.monotonic!, loopbackStart.monotonic!)
        let monotonicDuration = monotonicEnd > monotonicStart ? Double(monotonicEnd - monotonicStart) / 1e9 : 0
        let duration = min(wallDuration, monotonicDuration)
        guard duration >= Double(input.seconds) else {
            return (.notCounted("the common interval of both collectors is shorter than \(input.seconds) s"), [])
        }
        let allDelta = (value(all[last]).0 - value(all[first]).0, value(all[last]).1 - value(all[first]).1)
        let loopbackDelta = (value(loopback[last]).0 - value(loopback[first]).0, value(loopback[last]).1 - value(loopback[first]).1)
        let details = [
            "confirmed_interval_s=\(String(format: "%.6f", duration))",
            "wall_clock_interval_s=\(String(format: "%.6f", wallDuration))",
            "monotonic_interval_s=\(String(format: "%.6f", monotonicDuration))",
            "all_interfaces_delta=\(allDelta.0) \(allDelta.1)",
            "loopback_delta=\(loopbackDelta.0) \(loopbackDelta.1)",
        ]
        guard allDelta == loopbackDelta else { return (.fail("traffic of the application outside loopback was observed"), details) }
        guard allDelta != (0, 0) else { return (.notCounted("no traffic of the application was observed"), details) }
        return (.pass, details)
    }
}
