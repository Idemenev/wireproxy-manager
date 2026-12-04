import Foundation

/// Расчёт показателей процесса по двум замерам (R-13, FR-030).
public enum MetricsCalculator {
    /// Процессорное время в наносекундах из единиц `mach_absolute_time`:
    /// умножение на числитель и деление на знаменатель `mach_timebase_info`
    /// без переполнения (R-13).
    public static func nanoseconds(ticks: UInt64, numerator: UInt32, denominator: UInt32) -> UInt64 {
        guard denominator > 0 else { return 0 }
        let product = ticks.multipliedFullWidth(by: UInt64(numerator))
        guard product.high < UInt64(denominator) else { return .max }
        return UInt64(denominator).dividingFullWidth(product).quotient
    }

    /// Показатели за интервал между замерами. Загрузка CPU — приращение
    /// процессорного времени, делённое на приращение реального времени, в
    /// процентах одного логического ядра: средняя за этот интервал, а не
    /// накопленная. Память — по последнему замеру; время работы — от
    /// `startedAt` до `now`. `nil` — интервала нет либо процессорное время
    /// уменьшилось: замеры не от одного процесса.
    public static func metrics(from previous: MetricsSample, to current: MetricsSample, startedAt: Date, now: Date) -> ProcessMetrics? {
        guard current.at > previous.at, current.usage.cpuTimeNanoseconds >= previous.usage.cpuTimeNanoseconds else { return nil }
        let interval = Double(current.at.nanoseconds - previous.at.nanoseconds)
        let busy = Double(current.usage.cpuTimeNanoseconds - previous.usage.cpuTimeNanoseconds)
        return ProcessMetrics(
            cpuPercent: busy / interval * 100, physicalFootprint: current.usage.physicalFootprintBytes,
            uptime: max(0, now.timeIntervalSince(startedAt)))
    }
}
