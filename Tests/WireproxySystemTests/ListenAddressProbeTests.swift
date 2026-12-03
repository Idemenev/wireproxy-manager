import Foundation
import Testing
import WireproxyCore
import WireproxySystem

/// Проверка занятости адресов прослушивания (R-11, FR-016). Только loopback.
@Suite(.serialized) struct ListenAddressProbeTests {
    /// Вызывает `body` с адресом сокета для числового адреса IPv4 или IPv6.
    static func withSocketAddress<Result>(
        host: String, port: UInt16, _ body: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Result
    ) -> Result? {
        var ipv4 = sockaddr_in()
        if inet_pton(AF_INET, host, &ipv4.sin_addr) == 1 {
            ipv4.sin_family = sa_family_t(AF_INET)
            ipv4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            ipv4.sin_port = port.bigEndian
            return withUnsafePointer(to: &ipv4) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body(AF_INET, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        var ipv6 = sockaddr_in6()
        guard inet_pton(AF_INET6, host, &ipv6.sin6_addr) == 1 else { return nil }
        ipv6.sin6_family = sa_family_t(AF_INET6)
        ipv6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        ipv6.sin6_port = port.bigEndian
        return withUnsafePointer(to: &ipv6) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body(AF_INET6, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
    }

    /// Занимает адрес сокетом теста; порт 0 — выбирает система. Возвращает дескриптор и порт.
    static func occupy(_ transport: ListenAddress.Transport, host: String, port: UInt16 = 0) -> (descriptor: Int32, port: UInt16)? {
        withSocketAddress(host: host, port: port) { family, address, length -> (Int32, UInt16)? in
            let descriptor = socket(family, transport == .tcp ? SOCK_STREAM : SOCK_DGRAM, 0)
            guard descriptor >= 0 else { return nil }
            guard bind(descriptor, address, length) == 0, transport == .udp || listen(descriptor, 1) == 0 else {
                close(descriptor)
                return nil
            }
            var actual = sockaddr_storage()
            var actualLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let named = withUnsafeMutablePointer(to: &actual) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &actualLength) }
            }
            // Порт лежит на одном месте в адресах обоих семейств.
            let actualPort = withUnsafePointer(to: &actual) {
                $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
            }
            guard named == 0 else {
                close(descriptor)
                return nil
            }
            return (descriptor, actualPort)
        } ?? nil
    }

    /// Сокет теста, занявший адрес loopback; порт выбирает система.
    final class Holder {
        private var descriptor: Int32
        let port: UInt16

        init(_ transport: ListenAddress.Transport, host: String = "127.0.0.1") throws {
            (descriptor, port) = try #require(ListenAddressProbeTests.occupy(transport, host: host))
        }

        /// Освобождает адрес; дескриптор закрывается один раз.
        func release() {
            if descriptor >= 0 { close(descriptor) }
            descriptor = -1
        }

        deinit { release() }
    }

    /// Порт, который только что был свободен: занят и сразу освобождён тестом.
    static func freePort(_ transport: ListenAddress.Transport, host: String = "127.0.0.1") throws -> UInt16 {
        let holder = try Holder(transport, host: host)
        holder.release()
        return holder.port
    }

    @Test func freeAddressesAreNotReported() throws {
        // Только что освобождённый порт может тут же занять другой тест этого же
        // прогона: тогда проверка повторяется с новыми портами.
        var reported: [[ListenAddress]] = []
        for _ in 0..<5 {
            let addresses = [
                ListenAddress(host: "127.0.0.1", port: try Self.freePort(.tcp), transport: .tcp),
                ListenAddress(host: "127.0.0.1", port: try Self.freePort(.udp), transport: .udp),
                ListenAddress(host: "::1", port: try Self.freePort(.tcp, host: "::1"), transport: .tcp),
                ListenAddress(host: "::1", port: try Self.freePort(.udp, host: "::1"), transport: .udp),
            ]
            reported.append(ListenAddressProbe().occupied(among: addresses))
            if reported.last == [] { break }
        }

        #expect(reported.last == [], "\(reported)")
        #expect(ListenAddressProbe().occupied(among: []) == [])
    }

    @Test func occupiedAddressIsReportedForItsTransportOnly() throws {
        let tcp = try Holder(.tcp)
        let udp = try Holder(.udp)
        let probe = ListenAddressProbe()

        #expect(
            probe.occupied(among: [ListenAddress(host: "127.0.0.1", port: tcp.port, transport: .tcp)])
                == [ListenAddress(host: "127.0.0.1", port: tcp.port, transport: .tcp)])
        #expect(
            probe.occupied(among: [ListenAddress(host: "127.0.0.1", port: udp.port, transport: .udp)])
                == [ListenAddress(host: "127.0.0.1", port: udp.port, transport: .udp)])
        // Тот же номер порта у другого вида сокета свободен.
        #expect(probe.occupied(among: [ListenAddress(host: "127.0.0.1", port: tcp.port, transport: .udp)]) == [])
        #expect(probe.occupied(among: [ListenAddress(host: "127.0.0.1", port: udp.port, transport: .tcp)]) == [])
    }

    @Test func allOccupiedAddressesAreCollectedInOrder() throws {
        let first = try Holder(.tcp)
        let second = try Holder(.udp)
        let third = try Holder(.tcp, host: "::1")
        let free = try Self.freePort(.tcp)
        let addresses = [
            ListenAddress(host: "::1", port: third.port, transport: .tcp),
            ListenAddress(host: "127.0.0.1", port: free, transport: .tcp),
            ListenAddress(host: "127.0.0.1", port: first.port, transport: .tcp),
            ListenAddress(host: "127.0.0.1", port: second.port, transport: .udp),
        ]

        #expect(ListenAddressProbe().occupied(among: addresses) == [addresses[0], addresses[2], addresses[3]])
    }

    @Test func probeSocketIsReleased() throws {
        let tcpPort = try Self.freePort(.tcp)
        let udpPort = try Self.freePort(.udp)
        let addresses = [
            ListenAddress(host: "127.0.0.1", port: tcpPort, transport: .tcp),
            ListenAddress(host: "127.0.0.1", port: udpPort, transport: .udp),
        ]
        let probe = ListenAddressProbe()

        // Проверка адрес не удерживает: повторная проверка и настоящий сервис его получают.
        #expect(probe.occupied(among: addresses) == [])
        #expect(probe.occupied(among: addresses) == [])
        for address in addresses {
            let taken = Self.occupy(address.transport, host: address.host, port: address.port)
            #expect(taken?.port == address.port)
            if let taken { close(taken.descriptor) }
        }
    }

    @Test func addressThatCannotBeBoundAtAllIsReported() {
        // Адрес, который системе не принадлежит, и запись, которая адресом не является.
        let addresses = [
            ListenAddress(host: "192.0.2.1", port: 18088, transport: .tcp),
            ListenAddress(host: "localhost", port: 18088, transport: .tcp),
            ListenAddress(host: "", port: 18088, transport: .udp),
        ]
        #expect(ListenAddressProbe().occupied(among: addresses) == addresses)
    }
}
