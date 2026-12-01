import Foundation

/// Один замер процесса (R-17).
public struct ResourceSample: Sendable, Equatable {
    /// Накопленное процессорное время, наносекунды.
    public var cpuTimeNanoseconds: UInt64
    public var physicalFootprintBytes: UInt64
    /// Максимум physical footprint за время жизни процесса; его ведёт ядро.
    public var lifetimeMaxFootprintBytes: UInt64
}

/// Чтение показателей процесса через `proc_pid_rusage`; права администратора не нужны.
public enum Sampler {
    public static func sample(pid: Int32) -> ResourceSample? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard status == 0 else { return nil }
        // Процессорное время приходит в единицах mach_absolute_time (R-13).
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = info.ri_user_time + info.ri_system_time
        let nanoseconds = ticks.multipliedFullWidth(by: UInt64(timebase.numer))
        let converted = UInt64(timebase.denom).dividingFullWidth(nanoseconds).quotient
        return ResourceSample(
            cpuTimeNanoseconds: converted,
            physicalFootprintBytes: info.ri_phys_footprint,
            lifetimeMaxFootprintBytes: info.ri_lifetime_max_phys_footprint
        )
    }

    /// Модель компьютера, например `Mac14,5`.
    public static func machineModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return "unknown" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    public static func systemVersion() -> String {
        ProcessInfo.processInfo.operatingSystemVersionString
    }
}

/// Всплеск активности: подряд идущие секунды с приращением процессорного времени не ниже порога.
public struct Burst: Sendable, Equatable {
    /// Номер первой секунды всплеска от начала замера, с нуля.
    public var startSecond: Int
    public var lengthSeconds: Int

    public init(startSecond: Int, lengthSeconds: Int) {
        self.startSecond = startSecond
        self.lengthSeconds = lengthSeconds
    }
}

/// Выделение всплесков активности по ежесекундным приращениям процессорного времени (R-17, SC-007).
public enum BurstDetection {
    /// Порог всплеска: 2 миллисекунды процессорного времени за секунду.
    public static let defaultThresholdNanoseconds: UInt64 = 2_000_000

    public static func bursts(
        inCPUDeltas deltas: [UInt64], thresholdNanoseconds: UInt64 = defaultThresholdNanoseconds
    ) -> [Burst] {
        var bursts: [Burst] = []
        for (second, delta) in deltas.enumerated() where delta >= thresholdNanoseconds {
            if let last = bursts.last, last.startSecond + last.lengthSeconds == second {
                bursts[bursts.count - 1].lengthSeconds += 1
            } else {
                bursts.append(Burst(startSecond: second, lengthSeconds: 1))
            }
        }
        return bursts
    }

    /// Интервалы в секундах между началами соседних всплесков.
    public static func startIntervals(of bursts: [Burst]) -> [Int] {
        zip(bursts, bursts.dropFirst()).map { $1.startSecond - $0.startSecond }
    }
}
