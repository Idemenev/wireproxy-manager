import Darwin
import Foundation
import WireproxyCore

/// Показатели процесса через `proc_pid_rusage` (R-13): тот же источник, что у
/// монитора активности; прав администратора не нужно, процесс не порождается.
/// Процессорное время приходит в единицах `mach_absolute_time` и
/// пересчитывается в наносекунды. Принадлежность процесса проверяет
/// вызывающий — по audit token (R-08).
public struct RusageReader: MetricsReader {
    public init() {}

    private static let timebase: mach_timebase_info_data_t = {
        var value = mach_timebase_info_data_t()
        mach_timebase_info(&value)
        return value
    }()

    public func usage(ofPID pid: Int32) -> ProcessUsage? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        let ticks = info.ri_user_time &+ info.ri_system_time
        return ProcessUsage(
            cpuTimeNanoseconds: MetricsCalculator.nanoseconds(ticks: ticks, numerator: Self.timebase.numer, denominator: Self.timebase.denom),
            physicalFootprintBytes: info.ri_phys_footprint)
    }
}
