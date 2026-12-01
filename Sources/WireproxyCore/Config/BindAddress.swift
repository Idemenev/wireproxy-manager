/// Адрес прослушивания локального сервиса wireproxy (FR-017,
/// contracts/config-subset.md, «Адрес прослушивания»).
///
/// Принимается единственная запись каждого адреса: `127.x.y.z:порт` с
/// десятичными октетами без ведущих нулей и `[::1]:порт`. Поэтому принятое
/// значение совпадает со своей нормальной формой, и сборка читает его так же.
public struct BindAddress: Sendable, Hashable {
    /// Почему значение ключа `BindAddress` не принято.
    public enum Failure: Error, Sendable, Hashable {
        /// Неверная форма адреса или порта.
        case malformed
        /// Адрес не из разрешённых; числовой адрес и порт, если они известны.
        case notAllowed(SocketEndpoint?)
        /// Значение — ссылка на окружение.
        case environmentReference
    }

    /// Числовой адрес loopback: `127.x.y.z` либо `::1`.
    public let host: String
    public let port: UInt16

    public static func parse(_ text: String) -> Result<BindAddress, Failure> {
        if text.hasPrefix("$") { return .failure(.environmentReference) }

        let hostText: Substring
        let portText: Substring
        let bracketed = text.hasPrefix("[")
        if bracketed {
            guard let close = text.firstIndex(of: "]") else { return .failure(.malformed) }
            let rest = text[text.index(after: close)...]
            guard rest.hasPrefix(":") else { return .failure(.malformed) }
            hostText = text[text.index(after: text.startIndex)..<close]
            portText = rest.dropFirst()
        } else {
            guard let colon = text.lastIndex(of: ":") else { return .failure(.malformed) }
            hostText = text[..<colon]
            portText = text[text.index(after: colon)...]
        }
        guard let port = decimalPort(portText) else { return .failure(.malformed) }
        let host = String(hostText)

        if bracketed {
            if host == "::1" { return .success(BindAddress(host: host, port: port)) }
            guard let address = IPAddress(host), let groups = ipv6Groups(host) else { return .failure(.malformed) }
            // Иная запись `::1` и адрес IPv4 в записи IPv6 — неверная форма.
            let isLoopback = groups.dropLast().allSatisfy { $0 == 0 } && groups.last == 1
            let isMappedIPv4 = groups.prefix(5).allSatisfy { $0 == 0 } && groups[5] == 0xffff
            if isLoopback || isMappedIPv4 { return .failure(.malformed) }
            return .failure(.notAllowed(SocketEndpoint(address: address, port: port)))
        }

        guard !host.contains(":") else { return .failure(.malformed) }
        // Нет хоста, имя хоста, `*`: сборка слушала бы не только loopback.
        guard let first = host.utf8.first, isDigit(first) else { return .failure(.notAllowed(nil)) }
        guard let octets = canonicalOctets(host), let address = IPAddress(host) else { return .failure(.malformed) }
        guard octets[0] == 127 else { return .failure(.notAllowed(SocketEndpoint(address: address, port: port))) }
        return .success(BindAddress(host: host, port: port))
    }

    /// Нормальная форма для канонического снимка.
    public var normalized: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    /// Десятичное число без знака и ведущих нулей.
    private static func decimal(_ text: Substring, maxDigits: Int) -> UInt32? {
        guard (1...maxDigits).contains(text.utf8.count), text.utf8.allSatisfy(isDigit) else { return nil }
        guard text.utf8.count == 1 || text.utf8.first != 48 else { return nil }
        return UInt32(text)
    }

    private static func decimalPort(_ text: Substring) -> UInt16? {
        guard let value = decimal(text, maxDigits: 5), (1...65535).contains(value) else { return nil }
        return UInt16(value)
    }

    /// Четыре десятичных октета без ведущих нулей.
    private static func canonicalOctets(_ host: String) -> [UInt32]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [UInt32] = []
        for part in parts {
            guard let value = decimal(part, maxDigits: 3), value <= 255 else { return nil }
            octets.append(value)
        }
        return octets
    }

    /// Восемь групп адреса IPv6, форму которого уже проверил `IPAddress`.
    private static func ipv6Groups(_ host: String) -> [UInt16]? {
        let halves = host.components(separatedBy: "::")
        let parsed = halves.map { half in half.split(separator: ":").compactMap { UInt16($0, radix: 16) } }
        guard halves.count == 2 else { return parsed[0].count == 8 ? parsed[0] : nil }
        let missing = 8 - parsed[0].count - parsed[1].count
        guard missing >= 1 else { return nil }
        return parsed[0] + [UInt16](repeating: 0, count: missing) + parsed[1]
    }
}
