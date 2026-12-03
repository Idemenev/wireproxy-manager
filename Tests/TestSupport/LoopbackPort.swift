import Foundation

/// Порты loopback для тестовых серверов.
public enum LoopbackPort {
    private static let range: Range<UInt16> = 20_000..<45_000
    private static let lock = NSLock()
    /// Следующий порт этого тестового процесса; начало — случайное.
    nonisolated(unsafe) private static var next = UInt16.random(in: range)

    /// Свободный порт `127.0.0.1` вне диапазона, из которого система выдаёт
    /// порты исходящим соединениям и сокетам без заданного порта. Порт из
    /// того диапазона, «только что бывший свободным», успевает занять
    /// соседний тест. Порты выдаются подряд: два теста одного процесса,
    /// идущие одновременно, один и тот же порт не получают — иначе вторая
    /// заглушка не смогла бы слушать, и оба теста говорили бы с первой.
    public static func free() -> UInt16? {
        for _ in 0..<64 {
            let port = lock.withLock { () -> UInt16 in
                let port = next
                next = next + 1 < range.upperBound ? next + 1 : range.lowerBound
                return port
            }
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard descriptor >= 0 else { return nil }
            defer { close(descriptor) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let isFree = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
            }
            if isFree { return port }
        }
        return nil
    }
}
