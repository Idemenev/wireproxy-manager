import Foundation

/// Вид локального сервиса wireproxy, который слушает адрес.
public enum ListenerKind: String, Sendable, Hashable, Codable {
    case http
    case socks5
    case sni
    case tcpClientTunnel
    case udpProxyTunnel
}

/// Запись экземпляра `instance.json` (data-model.md `InstanceRecord`,
/// contracts/storage.md). Секретов не содержит: для прокси — только имена
/// служебных переменных с именем и паролем.
public struct InstanceRecord: Sendable, Equatable {
    public enum State: String, Sendable, Codable {
        case launching
        case running
    }

    public struct Listener: Sendable, Equatable, Codable {
        public var kind: ListenerKind
        public var host: String
        public var port: UInt16

        public init(kind: ListenerKind, host: String, port: UInt16) {
            self.kind = kind
            self.host = host
            self.port = port
        }
    }

    public struct Proxy: Sendable, Equatable, Codable {
        public var kind: ProxyKind
        public var host: String
        public var port: UInt16
        public var usernameVariable: String?
        public var passwordVariable: String?

        public init(kind: ProxyKind, host: String, port: UInt16, usernameVariable: String?, passwordVariable: String?) {
            self.kind = kind
            self.host = host
            self.port = port
            self.usernameVariable = usernameVariable
            self.passwordVariable = passwordVariable
        }

        /// Отсутствующее имя переменной записывается как `null` (contracts/storage.md).
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(kind, forKey: .kind)
            try container.encode(host, forKey: .host)
            try container.encode(port, forKey: .port)
            try container.encode(usernameVariable, forKey: .usernameVariable)
            try container.encode(passwordVariable, forKey: .passwordVariable)
        }
    }

    public var state: State
    public var bootSessionUUID: String
    public var launchMarker: String
    public var executablePath: String
    public var listeners: [Listener]
    public var proxies: [Proxy]
    public var pid: Int32?
    public var pidVersion: Int32?
    public var processStartTime: ProcessStartTime?

    /// Запись намерения запуска: сохраняется до запуска процесса.
    public static func launching(
        bootSessionUUID: String, launchMarker: String, executablePath: String, listeners: [Listener], proxies: [Proxy]
    ) -> InstanceRecord {
        InstanceRecord(
            state: .launching, bootSessionUUID: bootSessionUUID, launchMarker: launchMarker,
            executablePath: executablePath, listeners: listeners, proxies: proxies,
            pid: nil, pidVersion: nil, processStartTime: nil)
    }

    /// Запись после подтверждения принадлежности.
    public func running(pid: Int32, pidVersion: Int32, processStartTime: ProcessStartTime) -> InstanceRecord {
        var record = self
        record.state = .running
        record.pid = pid
        record.pidVersion = pidVersion
        record.processStartTime = processStartTime
        return record
    }

    /// Допустима ли запись: состав полей по состоянию, адреса, имена служебных переменных.
    public var isValid: Bool {
        guard !bootSessionUUID.isEmpty, UUID(uuidString: launchMarker) != nil, executablePath.hasPrefix("/") else {
            return false
        }
        switch state {
        case .launching:
            guard pid == nil, pidVersion == nil, processStartTime == nil else { return false }
        case .running:
            guard let pid, pid > 0, pidVersion != nil, processStartTime != nil else { return false }
        }
        guard listeners.allSatisfy({ IPAddress($0.host) != nil && $0.port != 0 }) else { return false }
        return proxies.allSatisfy { proxy in
            IPAddress(proxy.host) != nil && proxy.port != 0
                && proxy.usernameVariable.map { Self.isCredentialVariable($0, kind: proxy.kind, role: "USERNAME") } ?? true
                && proxy.passwordVariable.map { Self.isCredentialVariable($0, kind: proxy.kind, role: "PASSWORD") } ?? true
        }
    }

    /// Имя служебной переменной с учётными данными прокси: фиксированный
    /// перечень `WIREPROXY_MANAGER_<вид>_<роль>_<номер>` (R-06).
    static func isCredentialVariable(_ name: String, kind: ProxyKind, role: String) -> Bool {
        let prefix = "WIREPROXY_MANAGER_\(kind == .http ? "HTTP" : "SOCKS5")_\(role)_"
        guard name.hasPrefix(prefix) else { return false }
        let number = name.dropFirst(prefix.count).utf8
        return (1...6).contains(number.count) && number.first != 48 && number.allSatisfy { (48...57).contains($0) }
    }

    /// Текст записи для сохранения.
    public func encoded() -> Data {
        let stored = Stored(
            state: state, bootSessionUUID: bootSessionUUID, launchMarker: launchMarker, executablePath: executablePath,
            listeners: listeners, proxies: proxies, pid: pid, pidVersion: pidVersion,
            processStartTime: processStartTime.map(Self.text(of:)))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(stored)) ?? Data()
    }

    /// Разбор сохранённой записи; `nil`, если она не разбирается или недопустима.
    public static func decoded(from data: Data) -> InstanceRecord? {
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        var startTime: ProcessStartTime?
        if let text = stored.processStartTime {
            guard let parsed = Self.startTime(from: text) else { return nil }
            startTime = parsed
        }
        let record = InstanceRecord(
            state: stored.state, bootSessionUUID: stored.bootSessionUUID, launchMarker: stored.launchMarker,
            executablePath: stored.executablePath, listeners: stored.listeners, proxies: stored.proxies,
            pid: stored.pid, pidVersion: stored.pidVersion, processStartTime: startTime)
        return record.isValid ? record : nil
    }

    private struct Stored: Codable {
        var state: State
        var bootSessionUUID: String
        var launchMarker: String
        var executablePath: String
        var listeners: [Listener]
        var proxies: [Proxy]
        var pid: Int32?
        var pidVersion: Int32?
        var processStartTime: String?
    }

    /// Время старта с микросекундами: `2026-11-30T12:00:01.123456Z`.
    private static func text(of time: ProcessStartTime) -> String {
        let seconds = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(time.seconds)))
        let microseconds = String(time.microseconds)
        return seconds.dropLast() + "." + String(repeating: "0", count: max(0, 6 - microseconds.count)) + microseconds + "Z"
    }

    private static func startTime(from text: String) -> ProcessStartTime? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 7, parts[1].hasSuffix("Z"),
            let microseconds = Int32(parts[1].dropLast()), microseconds >= 0,
            let date = ISO8601DateFormatter().date(from: parts[0] + "Z")
        else { return nil }
        return ProcessStartTime(seconds: Int64(date.timeIntervalSince1970), microseconds: microseconds)
    }
}
