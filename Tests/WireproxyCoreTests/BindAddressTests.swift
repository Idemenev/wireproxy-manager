import Testing
import WireproxyCore

/// Адрес прослушивания (FR-017, contracts/config-subset.md, «Адрес прослушивания»).
@Suite struct BindAddressTests {
    static func endpoint(_ address: String, _ port: UInt16) -> SocketEndpoint? {
        IPAddress(address).map { SocketEndpoint(address: $0, port: port) }
    }

    @Test(arguments: [
        ("127.0.0.1:8088", "127.0.0.1", UInt16(8088)),
        ("127.0.0.1:1", "127.0.0.1", 1),
        ("127.0.0.1:65535", "127.0.0.1", 65535),
        ("127.255.0.10:1080", "127.255.0.10", 1080),
        ("127.0.0.53:53", "127.0.0.53", 53),
    ])
    func loopbackIPv4AddressIsAccepted(text: String, host: String, port: UInt16) throws {
        let address = try BindAddress.parse(text).get()
        #expect(address.host == host)
        #expect(address.port == port)
        #expect(address.normalized == text)
    }

    @Test func loopbackIPv6AddressIsAccepted() throws {
        let address = try BindAddress.parse("[::1]:1080").get()
        #expect(address.host == "::1")
        #expect(address.port == 1080)
        #expect(address.normalized == "[::1]:1080")
    }

    @Test(arguments: [
        // Краткие формы и ведущие нули.
        "127.1:8088", "127.0.1:8088", "127.0.0.01:8088", "0127.0.0.1:8088", "127.0.0.1.1:8088", "127.0.0.256:8088",
        "0x7f.0.0.1:8088", "2130706433:8088",
        // Иная запись `::1` и адрес со вложенным IPv4.
        "[0:0:0:0:0:0:0:1]:1080", "[::0001]:1080", "[0::1]:1080", "[::ffff:127.0.0.1]:1080", "[::ffff:7f00:1]:1080",
        "::1:1080", "[::1]1080", "[::1]", "[::1]:", "[::1%lo0]:1080",
        // Порт.
        "127.0.0.1:0", "127.0.0.1:http", "127.0.0.1:65536", "127.0.0.1:08088", "127.0.0.1:+8088", "127.0.0.1:-1",
        "127.0.0.1: 8088", "127.0.0.1:", "127.0.0.1", "127.0.0.1:80:80", "127.0.0.1:8088 ",
        "", " ", ":", "[]:8088",
    ])
    func wrongFormOfAddressOrPortIsMalformed(text: String) {
        #expect(BindAddress.parse(text) == .failure(.malformed))
    }

    @Test(arguments: [
        ("0.0.0.0:8088", "0.0.0.0", UInt16(8088)),
        ("192.168.1.10:8088", "192.168.1.10", 8088),
        ("10.0.0.1:1080", "10.0.0.1", 1080),
        ("126.255.255.255:8088", "126.255.255.255", 8088),
        ("128.0.0.1:8088", "128.0.0.1", 8088),
        ("[::]:1080", "::", 1080),
        ("[fe80::1]:1080", "fe80::1", 1080),
        ("[2001:db8::1]:1080", "2001:db8::1", 1080),
    ])
    func numericAddressOutsideLoopbackIsNotAllowed(text: String, address: String, port: UInt16) {
        #expect(BindAddress.parse(text) == .failure(.notAllowed(Self.endpoint(address, port))))
    }

    @Test(arguments: ["localhost:8088", "LOCALHOST:8088", "proxy.example:8088", "example-host:1080", ":8088", "*:8088"])
    func hostNameOrMissingHostIsNotAllowed(text: String) {
        #expect(BindAddress.parse(text) == .failure(.notAllowed(nil)))
    }

    @Test(arguments: ["$WPM_FIXTURE_BIND_ADDRESS", "$BIND", "$$127.0.0.1:8088", "$"])
    func environmentReferenceIsRefused(text: String) {
        #expect(BindAddress.parse(text) == .failure(.environmentReference))
    }
}
