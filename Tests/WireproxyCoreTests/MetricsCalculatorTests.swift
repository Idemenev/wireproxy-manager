import Foundation
import Testing
import WireproxyCore

/// Расчёт показателей процесса (FR-030; data-model.md `ProcessMetrics.cpuPercent`,
/// `ProcessMetrics.physicalFootprint`, `ProcessMetrics.uptime`; R-13; сценарии 6 и 7
/// истории 4): загрузка CPU — средняя за интервал, 100 % — одно логическое ядро.
@Suite struct MetricsCalculatorTests {
    static let startedAt = Date(timeIntervalSince1970: 1_796_299_588)

    static func sample(cpuSeconds: Double, footprint: UInt64 = 150_000_000, at seconds: Double) -> MetricsSample {
        MetricsSample(
            usage: ProcessUsage(cpuTimeNanoseconds: UInt64(cpuSeconds * 1e9), physicalFootprintBytes: footprint),
            at: MonotonicInstant(nanoseconds: UInt64(seconds * 1e9)))
    }

    static func cpu(_ previous: MetricsSample, _ current: MetricsSample) -> Double? {
        MetricsCalculator.metrics(from: previous, to: current, startedAt: startedAt, now: startedAt.addingTimeInterval(60))?.cpuPercent
    }

    @Test(arguments: [(5.0, 100.0), (2.5, 50.0), (0.0, 0.0), (10.0, 200.0)])
    func theLoadIsTheAverageOverTheIntervalInUnitsOfOneCore(cpuSeconds: Double, percent: Double) throws {
        // Пятисекундный интервал: 5 секунд процессорного времени — одно ядро целиком.
        let value = try #require(Self.cpu(Self.sample(cpuSeconds: 1, at: 100), Self.sample(cpuSeconds: 1 + cpuSeconds, at: 105)))
        #expect(abs(value - percent) < 0.001)
    }

    @Test func theLoadReflectsTheCurrentIntervalNotTheAccumulatedTime() throws {
        // Пять секунд полной нагрузки, затем простой: значение снижается (сценарий 7 истории 4).
        let a = Self.sample(cpuSeconds: 0, at: 0)
        let b = Self.sample(cpuSeconds: 5, at: 5)
        let c = Self.sample(cpuSeconds: 5.1, at: 10)
        let busy = try #require(Self.cpu(a, b))
        let idle = try #require(Self.cpu(b, c))
        #expect(abs(busy - 100) < 0.001)
        #expect(abs(idle - 2) < 0.001)
    }

    @Test func memoryIsTheCurrentFootprintAndUptimeCountsFromTheStart() throws {
        let metrics = try #require(
            MetricsCalculator.metrics(
                from: Self.sample(cpuSeconds: 0, footprint: 1, at: 0), to: Self.sample(cpuSeconds: 1, footprint: 157_286_400, at: 1),
                startedAt: Self.startedAt, now: Self.startedAt.addingTimeInterval(4_325)))
        #expect(metrics.physicalFootprint == 157_286_400)
        #expect(metrics.uptime == 4_325)
    }

    @Test func noValueWithoutAnIntervalOrWhenTheTimeWentBack() {
        // Нулевой интервал; процессорное время уменьшилось — это уже не тот процесс.
        #expect(Self.cpu(Self.sample(cpuSeconds: 1, at: 5), Self.sample(cpuSeconds: 2, at: 5)) == nil)
        #expect(Self.cpu(Self.sample(cpuSeconds: 3, at: 0), Self.sample(cpuSeconds: 2, at: 5)) == nil)
    }

    @Test func processorTimeIsConvertedWithTheTimebaseOfTheSystem() {
        // Apple Silicon: 125/3 наносекунды на единицу `mach_absolute_time`; Intel — 1/1.
        #expect(MetricsCalculator.nanoseconds(ticks: 24_000_000, numerator: 125, denominator: 3) == 1_000_000_000)
        #expect(MetricsCalculator.nanoseconds(ticks: 1_000, numerator: 1, denominator: 1) == 1_000)
        // Большое значение: произведение больше 64 бит, переполнения нет.
        let ticks = UInt64.max / 50
        #expect(MetricsCalculator.nanoseconds(ticks: ticks, numerator: 125, denominator: 3) == (ticks / 3) * 125 + (ticks % 3) * 125 / 3)
    }
}
