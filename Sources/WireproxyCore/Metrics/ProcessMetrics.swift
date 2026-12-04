import Foundation

/// Показатели процесса для меню (data-model.md `ProcessMetrics.cpuPercent`,
/// `ProcessMetrics.physicalFootprint`, `ProcessMetrics.uptime`; FR-030).
/// Существуют, только пока меню открыто (FR-031).
public struct ProcessMetrics: Sendable, Equatable {
    /// Проценты одного логического ядра, среднее за интервал измерения.
    public var cpuPercent: Double
    /// Байты.
    public var physicalFootprint: UInt64
    /// Секунды с `startedAt`.
    public var uptime: TimeInterval

    public init(cpuPercent: Double, physicalFootprint: UInt64, uptime: TimeInterval) {
        self.cpuPercent = cpuPercent
        self.physicalFootprint = physicalFootprint
        self.uptime = uptime
    }
}

/// Замер ресурсов процесса вместе с моментом замера на монотонной шкале.
public struct MetricsSample: Sendable, Equatable {
    public var usage: ProcessUsage
    public var at: MonotonicInstant

    public init(usage: ProcessUsage, at: MonotonicInstant) {
        self.usage = usage
        self.at = at
    }
}
