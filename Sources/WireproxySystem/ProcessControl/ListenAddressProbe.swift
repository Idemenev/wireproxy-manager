import Foundation
import WireproxyCore

/// Проверка занятости адресов прослушивания (R-11): пробный сокет того же
/// вида, что у сервиса wireproxy, занимает адрес и сразу освобождает его.
/// Чужие процессы при этом не затрагиваются. Адрес, который занять не удалось
/// по любой причине, считается недоступным.
public struct ListenAddressProbe: AddressProbe {
    public init() {}

    public func occupied(among addresses: [ListenAddress]) -> [ListenAddress] {
        addresses.filter { !Self.canBind($0) }
    }

    private static func canBind(_ address: ListenAddress) -> Bool {
        var ipv4 = sockaddr_in()
        if inet_pton(AF_INET, address.host, &ipv4.sin_addr) == 1 {
            ipv4.sin_family = sa_family_t(AF_INET)
            ipv4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            ipv4.sin_port = address.port.bigEndian
            return withUnsafePointer(to: &ipv4) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    canBind(AF_INET, address.transport, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        var ipv6 = sockaddr_in6()
        guard inet_pton(AF_INET6, address.host, &ipv6.sin6_addr) == 1 else { return false }
        ipv6.sin6_family = sa_family_t(AF_INET6)
        ipv6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        ipv6.sin6_port = address.port.bigEndian
        return withUnsafePointer(to: &ipv6) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                canBind(AF_INET6, address.transport, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
    }

    private static func canBind(
        _ family: Int32, _ transport: ListenAddress.Transport, _ address: UnsafePointer<sockaddr>, _ length: socklen_t
    ) -> Bool {
        let descriptor = socket(family, transport == .tcp ? SOCK_STREAM : SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        if transport == .tcp {
            // Как слушающий сокет TCP сборки: адрес, недавно освобождённый
            // прежним экземпляром, занятым не считается.
            var reuse: Int32 = 1
            _ = setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        }
        return bind(descriptor, address, length) == 0
    }
}
