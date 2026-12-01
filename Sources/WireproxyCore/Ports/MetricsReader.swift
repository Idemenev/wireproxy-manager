/// Один замер ресурсов процесса (R-13).
public struct ProcessUsage: Sendable, Equatable {
    /// Накопленное процессорное время процесса в наносекундах.
    public var cpuTimeNanoseconds: UInt64
    public var physicalFootprintBytes: UInt64

    public init(cpuTimeNanoseconds: UInt64, physicalFootprintBytes: UInt64) {
        self.cpuTimeNanoseconds = cpuTimeNanoseconds
        self.physicalFootprintBytes = physicalFootprintBytes
    }
}

/// Порт показателей процесса; `nil`, если система сведений не дала (R-13).
public protocol MetricsReader: Sendable {
    func usage(ofPID pid: Int32) -> ProcessUsage?
}
