import Foundation

/// Вид прокси: тип секции конфигурации.
public enum ProxyKind: String, Sendable, Hashable, Codable {
    case http
    case socks5
}

/// Причина неудачной проверки соединения (FR-024).
public enum CheckFailureReason: Sendable, Hashable, CaseIterable {
    case connectionFailed
    case timedOut
    case unexpectedResponse
    case tlsError
}

/// Имя и пароль прокси. Только в памяти; в сообщения приложения не входят (FR-037).
public struct ProxyCredentials: Sendable, Equatable {
    public var username: String
    public var password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

/// Один проверочный запрос через один прокси (R-12).
public struct ProbeRequest: Sendable, Equatable {
    public var proxyKind: ProxyKind
    public var proxyHost: String
    public var proxyPort: UInt16
    public var credentials: ProxyCredentials?
    public var checkURL: URL

    public init(proxyKind: ProxyKind, proxyHost: String, proxyPort: UInt16, credentials: ProxyCredentials?, checkURL: URL) {
        self.proxyKind = proxyKind
        self.proxyHost = proxyHost
        self.proxyPort = proxyPort
        self.credentials = credentials
        self.checkURL = checkURL
    }
}

/// Итог проверочного запроса. Из системной ошибки остаётся только код (R-26).
public enum ProbeOutcome: Sendable, Equatable {
    case success
    case failure(reason: CheckFailureReason, systemErrorCode: Int32?)
}

/// Порт пробы соединения. Запрос идёт только через указанный прокси;
/// отмена задачи отменяет запрос (R-12).
public protocol ConnectivityProbe: Sendable {
    func check(_ request: ProbeRequest) async -> ProbeOutcome
}
