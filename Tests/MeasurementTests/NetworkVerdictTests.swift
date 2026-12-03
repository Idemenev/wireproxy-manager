import Foundation
import Testing
import wpm_measure

/// Вердикт по наблюдению `nettop` за обменом приложения (P1.7; SC-011,
/// SC-014). Сборщиков три: без отбора, loopback и внешние интерфейсы.
/// Отсутствие строк — не доказательство отсутствия обмена: PASS требует,
/// чтобы приращения счётчиков без отбора и loopback совпали за подтверждённый
/// общий интервал полной продолжительности. Счётчики `nettop` накопительные:
/// в них входят байты соединений, открытых до начала наблюдения.
@Suite struct NetworkVerdictTests {
    typealias Verdict = NetworkVerdict.Verdict
    static let pid: Int32 = 4242
    static let header = "time,,interface,state,bytes_in,bytes_out,rx_dupe,rx_ooo,re-tx,rtt_avg,rcvsize,tx_win,tc_class,tc_mgt,cc_algo,P,C,R,W,arch,"

    /// Вывод сборщика, как его сохраняет `watch-network.sh`: по выборке на
    /// элемент; `nil` — строки процесса в выборке нет. У каждой строки впереди
    /// монотонная отметка поступления: по умолчанию она идёт вместе с
    /// настенными часами, от 1,05 с при начале 10:00:00. `wallShift` — перевод
    /// настенных часов начиная с выборки `from`: на монотонные отметки он не влияет.
    static func text(
        _ samples: [(Int, Int)?], start: Double = 36_000, step: Double = 1, skew: Double = 0, name: String = "WireproxyManager.4242",
        wallShift: (from: Int, by: Double)? = nil, monotonicStep: Double? = nil
    ) -> String {
        var lines: [String] = []
        for (index, sample) in samples.enumerated() {
            let elapsed = start - 36_000 + Double(index) * (monotonicStep ?? step) + skew
            let stamp = UInt64((1.05 + elapsed) * 1e9)
            lines.append("\(stamp) \(header)")
            guard let sample else { continue }
            var moment = start + Double(index) * step + skew
            if let wallShift, index >= wallShift.from { moment += wallShift.by }
            let hours = Int(moment) / 3600
            let minutes = Int(moment) % 3600 / 60
            let seconds = moment.truncatingRemainder(dividingBy: 60)
            let time = String(format: "%02d:%02d:%09.6f", hours, minutes, seconds)
            lines.append("\(stamp) \(time),\(name),,,\(sample.0),\(sample.1),0,0,0,,,,,,,,,,,,")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Обмен по loopback: до наблюдения соединений нет, затем две проверки.
    static let loopbackTraffic: [(Int, Int)?] = [nil, nil, (100, 50), (100, 50), (300, 120), (300, 120), (300, 120), (500, 200), (500, 200), (500, 200)]
    static let silent: [(Int, Int)?] = Array(repeating: nil, count: 10)

    static func input(
        all: [(Int, Int)?] = loopbackTraffic, loopback: [(Int, Int)?] = loopbackTraffic, external: [(Int, Int)?] = silent,
        seconds: Int = 6, samples: Int = 10, identityAfter: String = "pid=4242 pid_version=7 start=1796285055.297761", step: Double = 1
    ) -> NetworkVerdict.Input {
        NetworkVerdict.Input(
            all: .init(text: text(all, step: step), startedAt: 1_000_000_000, endedAt: 11_000_000_000),
            loopback: .init(text: text(loopback, step: step), startedAt: 1_010_000_000, endedAt: 11_010_000_000),
            external: .init(text: text(external, step: step), startedAt: 1_020_000_000, endedAt: 11_020_000_000),
            pid: pid, seconds: seconds, samples: samples, identityBefore: "pid=4242 pid_version=7 start=1796285055.297761",
            identityAfter: identityAfter)
    }

    static func isNotCounted(_ verdict: Verdict) -> Bool {
        if case .notCounted = verdict { true } else { false }
    }

    static func isFail(_ verdict: Verdict) -> Bool {
        if case .fail = verdict { true } else { false }
    }

    // MARK: - Достоверное наблюдение

    @Test func equalIncrementsOnLoopbackOverTheWholeIntervalPass() {
        #expect(NetworkVerdict.evaluate(Self.input()) == .pass)
    }

    @Test func countersOfConnectionsOpenBeforeTheObservationAreComparedByIncrements() {
        // Соединение по loopback открыто до начала: в первой выборке уже есть его байты.
        let traffic: [(Int, Int)?] = [(900, 400), (900, 400), (1000, 450), (1000, 450), (1000, 450), (1200, 500), (1200, 500), (1200, 500), (1300, 600), (1300, 600)]
        #expect(NetworkVerdict.evaluate(Self.input(all: traffic, loopback: traffic)) == .pass)
    }

    // MARK: - Обмен вне loopback

    @Test func trafficOnAnExternalInterfaceFails() {
        // Строка процесса, раз появившись, остаётся во всех следующих выборках.
        var external = Self.silent
        for index in 5..<external.count { external[index] = (0, 40) }
        #expect(Self.isFail(NetworkVerdict.evaluate(Self.input(external: external))))
    }

    @Test func externalTrafficFailsEvenWhenAnotherCollectorIsDefective() {
        var external = Self.silent
        for index in 5..<external.count { external[index] = (0, 40) }
        var input = Self.input(external: external)
        input.loopback.exitCode = 1
        #expect(Self.isFail(NetworkVerdict.evaluate(input)))
    }

    @Test func equalMaximaWithDifferentIncrementsFail() {
        // Максимумы равны, но за интервал обмен без отбора больше обмена по loopback:
        // часть его прошла не через loopback.
        let all: [(Int, Int)?] = [(0, 0), (0, 0), (100, 50), (100, 50), (300, 120), (300, 120), (300, 120), (500, 200), (500, 200), (500, 200)]
        let loopback: [(Int, Int)?] = [(200, 80), (200, 80), (200, 80), (200, 80), (300, 120), (300, 120), (300, 120), (500, 200), (500, 200), (500, 200)]
        #expect(Self.isFail(NetworkVerdict.evaluate(Self.input(all: all, loopback: loopback))))
    }

    @Test func noTrafficIsNotCounted() {
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(Self.input(all: Self.silent, loopback: Self.silent))))
    }

    // MARK: - Пустые, неполные и ошибочные данные

    @Test func anEmptyExternalCollectorIsNotCounted() {
        var input = Self.input()
        input.external.text = ""
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func aTruncatedExternalCollectorIsNotCounted() {
        var input = Self.input()
        input.external.text = Self.text(Array(Self.silent.prefix(5)))
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test(arguments: [("external", Int32(64)), ("all", 1), ("loopback", 1)])
    func aCollectorThatEndedWithAnErrorIsNotCounted(collector: String, code: Int32) {
        var input = Self.input()
        switch collector {
        case "all": input.all.exitCode = code
        case "loopback": input.loopback.exitCode = code
        default:
            input.external.exitCode = code
            input.external.text = "nettop [-n][-m <route | tcp | udp>][-t <interface-type>]\n"
        }
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func aCorruptedLineIsNotCounted() {
        var input = Self.input()
        input.loopback.text = input.loopback.text.replacingOccurrences(of: ",300,120,", with: ",3x0,120,")
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func aLineOfAnotherProcessIsNotCounted() {
        var input = Self.input()
        input.external.text += "10050000000 10:00:09.000000,Safari.977,,,0,0,0,0,0,,,,,,,,,,,,\n"
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func aRowThatDisappearsIsNotCounted() {
        var loopback = Self.loopbackTraffic
        loopback[5] = nil
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(Self.input(loopback: loopback))))
    }

    @Test func aDecreasingCounterIsNotCounted() {
        var all = Self.loopbackTraffic
        all[5] = (200, 100)
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(Self.input(all: all))))
    }

    // MARK: - Общий интервал и тот же экземпляр

    @Test func anotherInstanceAfterTheObservationIsNotCounted() {
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(Self.input(identityAfter: "pid=4242 pid_version=8 start=1796285099.000001"))))
    }

    @Test func collectorsStartedFarApartAreNotCounted() {
        var input = Self.input()
        input.external.startedAt += 2_000_000_000
        input.external.endedAt += 2_000_000_000
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func aStepOfTheWallClockBetweenSamplesIsNotCounted() {
        // Настенные часы переведены: выборки одного сборщика идут не через секунду.
        var input = Self.input()
        let first = Self.text(Array(Self.loopbackTraffic.prefix(5)))
        let second = Self.text(Array(Self.loopbackTraffic.suffix(5)), start: 36_000 + 5 + 30)
        input.all.text = first + second
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func samplesOfTheTwoCollectorsTooFarApartAreNotCounted() {
        // Выборки loopback сдвинуты на 0,7 с: общей тихой границы нет.
        var input = Self.input()
        input.loopback.text = Self.text(Self.loopbackTraffic, skew: 0.7)
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func aConfirmedIntervalShorterThanRequiredIsNotCounted() {
        // Тихие границы есть только в середине: подтверждено меньше шести секунд.
        let busy: [(Int, Int)?] = [(10, 1), (20, 2), (30, 3), (40, 4), (40, 4), (50, 5), (50, 5), (60, 6), (70, 7), (80, 8)]
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(Self.input(all: busy, loopback: busy))))
    }

    @Test(arguments: [0.5, 0.95])
    func anIntervalThatIsShorterInTimeThanRequiredIsNotCounted(step: Double) {
        // Шесть промежутков между выборками, но выборки чаще раза в секунду: подтверждено меньше шести секунд.
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(Self.input(step: step))))
    }

    @Test func theDurationIsTheIntersectionOfTheIntervalsOfBothCollectors() {
        // Интервал без отбора — 2,00 — 8,00 с, loopback — 2,35 — 8,05 с: общий — 5,65 с из 6.
        var input = Self.input()
        input.loopback.text = Self.text(Self.loopbackTraffic, start: 36_000.45, step: 0.95)
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func fewerSamplesThanRequestedAreNotCounted() {
        var input = Self.input()
        input.samples = 12
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    // MARK: - Усечённый вывод и монотонная длительность (P1.7, повторное ревью)

    /// Последняя строка оборвана сразу после `bytes_out`, перевода строки нет.
    static let truncatedLastLine: String = {
        let whole = text(loopbackTraffic)
        let suffix = ",0,0,0,,,,,,,,,,,,\n"
        precondition(whole.hasSuffix(suffix))
        return String(whole.dropLast(suffix.count))
    }()

    /// Внешний сборщик: последний заголовок оборван после `bytes_out`, перевод строки есть.
    static let externalWithTruncatedHeader: String = {
        let whole = text(silent)
        let cut = header.components(separatedBy: ",rx_dupe").first!
        let range = whole.range(of: header + "\n", options: .backwards)!
        return whole.replacingCharacters(in: range, with: cut + "\n")
    }()

    @Test func aHeaderCutAfterBytesOutIsNotCounted() {
        var input = Self.input()
        input.external.text = Self.externalWithTruncatedHeader
        #expect(input.external.text.hasSuffix(" time,,interface,state,bytes_in,bytes_out\n"))
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func aHeaderWithOtherColumnsIsNotCounted() {
        var input = Self.input()
        input.loopback.text = input.loopback.text.replacingOccurrences(of: "rx_dupe,rx_ooo", with: "rx_ooo,rx_dupe")
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func aLastLineCutAfterBytesOutIsNotCounted() {
        var input = Self.input()
        input.all.text = Self.truncatedLastLine
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func aLineWithoutTheRemainingFieldsIsNotCounted() {
        // Перевод строки есть, но полей меньше, чем в заголовке.
        var input = Self.input()
        input.loopback.text = input.loopback.text.replacingOccurrences(of: ",300,120,0,0,0,,,,,,,,,,,,\n", with: ",300,120\n")
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test func aStepOfTheWallClockInsideTheToleranceDoesNotLengthenTheInterval() {
        // Выборки идут через 0,991(6) с: общий интервал — 5,95 с из 6. Настенные
        // часы переведены на +80 мс внутри интервала: по ним шаг — 1,07 с, в
        // пределах допуска, а интервал — 6,03 с. Монотонные отметки дают 5,95 с.
        var input = Self.input()
        let step = 5.95 / 6
        input.all.text = Self.text(Self.loopbackTraffic, step: step, wallShift: (from: 5, by: 0.08))
        input.loopback.text = Self.text(Self.loopbackTraffic, step: step, wallShift: (from: 5, by: 0.08))
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    @Test(arguments: ["status", "stamps"])
    func sixSecondsOfWallClockInFourMonotonicSecondsAreNotCounted(source: String) {
        // По настенным часам выборки идут раз в секунду, общий интервал — 6 с;
        // монотонно сборщики работали 4 с.
        var input = Self.input()
        if source == "status" {
            for keyPath in [\NetworkVerdict.Input.all, \.loopback, \.external] {
                input[keyPath: keyPath].endedAt = input[keyPath: keyPath].startedAt + 4_000_000_000
            }
        } else {
            input.all.text = Self.text(Self.loopbackTraffic, monotonicStep: 0.4)
            input.loopback.text = Self.text(Self.loopbackTraffic, monotonicStep: 0.4)
        }
        #expect(Self.isNotCounted(NetworkVerdict.evaluate(input)))
    }

    // MARK: - Расхождение выборок не прячет внешний обмен

    @Test func externalTrafficInsideTheIntervalFailsEvenWhenTheExternalCollectorSawNothing() {
        // Обмен на неопределённом интерфейсе: виден только без отбора.
        var all = Self.loopbackTraffic
        for index in 4..<all.count { all[index] = all[index].map { ($0.0 + 64, $0.1 + 64) } }
        #expect(Self.isFail(NetworkVerdict.evaluate(Self.input(all: all))))
    }
}
