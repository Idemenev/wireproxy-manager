import Foundation
import Testing
import wpm_measure

/// Выделение всплесков активности для SC-007 (R-17): всплеск — секунда, за
/// которую процессорное время выросло не меньше чем на 2 миллисекунды.
@Suite struct BurstDetectionTests {
    static let ms: UInt64 = 1_000_000

    @Test func quietSeriesHasNoBursts() {
        #expect(BurstDetection.bursts(inCPUDeltas: []) == [])
        #expect(BurstDetection.bursts(inCPUDeltas: [0, 100_000, 1_999_999, 0]) == [])
    }

    @Test func thresholdIsTwoMillisecondsInclusive() {
        #expect(BurstDetection.defaultThresholdNanoseconds == 2 * Self.ms)
        #expect(BurstDetection.bursts(inCPUDeltas: [0, 2 * Self.ms, 0]) == [Burst(startSecond: 1, lengthSeconds: 1)])
        #expect(BurstDetection.bursts(inCPUDeltas: [0, 2 * Self.ms - 1, 0]) == [])
    }

    @Test func consecutiveActiveSecondsAreOneBurst() {
        let deltas: [UInt64] = [0, 5 * Self.ms, 3 * Self.ms, 0, 0, 4 * Self.ms]
        #expect(
            BurstDetection.bursts(inCPUDeltas: deltas) == [
                Burst(startSecond: 1, lengthSeconds: 2),
                Burst(startSecond: 5, lengthSeconds: 1),
            ])
    }

    @Test func burstsAtTheEdgesOfTheSeriesAreCounted() {
        let deltas: [UInt64] = [9 * Self.ms, 0, 0, 9 * Self.ms]
        #expect(
            BurstDetection.bursts(inCPUDeltas: deltas) == [
                Burst(startSecond: 0, lengthSeconds: 1),
                Burst(startSecond: 3, lengthSeconds: 1),
            ])
    }

    @Test func intervalsAreMeasuredBetweenBurstStarts() {
        var deltas = [UInt64](repeating: 0, count: 185)
        deltas[2] = 6 * Self.ms
        deltas[3] = 2 * Self.ms
        deltas[62] = 6 * Self.ms
        deltas[121] = 6 * Self.ms
        deltas[181] = 6 * Self.ms
        let bursts = BurstDetection.bursts(inCPUDeltas: deltas)

        #expect(bursts.map(\.startSecond) == [2, 62, 121, 181])
        #expect(BurstDetection.startIntervals(of: bursts) == [60, 59, 60])
        #expect(BurstDetection.startIntervals(of: bursts).min() == 59)
        #expect(BurstDetection.startIntervals(of: Array(bursts.prefix(1))) == [])
        #expect(BurstDetection.startIntervals(of: []) == [])
    }

    @Test func thresholdCanBeChanged() {
        let deltas: [UInt64] = [1 * Self.ms, 3 * Self.ms, 6 * Self.ms]
        #expect(BurstDetection.bursts(inCPUDeltas: deltas, thresholdNanoseconds: 5 * Self.ms).map(\.startSecond) == [2])
        #expect(BurstDetection.bursts(inCPUDeltas: deltas, thresholdNanoseconds: 1 * Self.ms).map(\.startSecond) == [0])
    }
}

/// Чтение показателей процесса через `proc_pid_rusage` (R-17).
@Suite struct SamplerTests {
    @Test func ownProcessHasFootprintAndGrowingCPUTime() throws {
        let first = try #require(Sampler.sample(pid: getpid()))
        // Израсходовать 50 миллисекунд процессорного времени процесса. Мерой служит
        // процессорное, а не настенное время: под нагрузкой поток могут вытеснять.
        func processCPUNanoseconds() -> UInt64 {
            var time = timespec()
            clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &time)
            return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
        }
        let target = processCPUNanoseconds() + 50_000_000
        var value: UInt64 = 1
        while processCPUNanoseconds() < target { value = value &* 6_364_136_223_846_793_005 &+ 1 }
        let second = try #require(Sampler.sample(pid: getpid()))

        #expect(value != 0)
        #expect(first.physicalFootprintBytes > 1_000_000)
        // Максимум за время жизни не убывает и покрывает любое более раннее значение. С
        // значением того же замера он не сравнивается: память процесса тестов меняется
        // другими потоками, пока система заполняет ответ.
        #expect(second.lifetimeMaxFootprintBytes >= first.lifetimeMaxFootprintBytes)
        #expect(second.lifetimeMaxFootprintBytes >= first.physicalFootprintBytes)
        #expect(second.cpuTimeNanoseconds >= first.cpuTimeNanoseconds + 40_000_000)
        #expect(second.cpuTimeNanoseconds < first.cpuTimeNanoseconds + 30_000_000_000)
    }

    @Test func missingProcessGivesNoSample() {
        #expect(Sampler.sample(pid: 0x3FFF_FFF0) == nil)
    }

    @Test func machineAndSystemAreReported() {
        #expect(!Sampler.machineModel().isEmpty)
        #expect(!Sampler.systemVersion().isEmpty)
    }
}
