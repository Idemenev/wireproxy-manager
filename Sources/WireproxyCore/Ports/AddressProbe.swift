/// Адрес локального сервиса wireproxy, который проверяется на занятость (R-11).
public struct ListenAddress: Sendable, Hashable {
    public enum Transport: Sendable, Hashable {
        case tcp
        case udp
    }

    /// Числовой адрес loopback в нормальной форме.
    public var host: String
    public var port: UInt16
    public var transport: Transport

    public init(host: String, port: UInt16, transport: Transport) {
        self.host = host
        self.port = port
        self.transport = transport
    }
}

/// Порт проверки занятости адресов: пробный сокет того же вида занимает адрес
/// и сразу освобождает его (R-11).
public protocol AddressProbe: Sendable {
    /// Возвращает занятые адреса из перечисленных, в том же порядке.
    func occupied(among addresses: [ListenAddress]) -> [ListenAddress]
}
