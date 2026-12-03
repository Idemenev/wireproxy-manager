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

/// Какой ответ адреса проверки считается успешным (FR-022).
public enum ExpectedResponse: Sendable, Equatable {
    /// Адрес по умолчанию: только код 204.
    case noContent
    /// Адрес, заданный пользователем: любой код 2xx.
    case anySuccess
}

/// Один проверочный запрос через один прокси (R-12).
public struct ProbeRequest: Sendable, Equatable {
    public var proxyKind: ProxyKind
    public var proxyHost: String
    public var proxyPort: UInt16
    public var credentials: ProxyCredentials?
    public var checkURL: URL
    public var expectedResponse: ExpectedResponse
    /// Срок проверки на шкале порта часов — один на всю проверку (FR-026):
    /// своего срока у пробы нет. К этому моменту запрос должен быть окончен.
    public var deadline: MonotonicInstant

    public init(
        proxyKind: ProxyKind, proxyHost: String, proxyPort: UInt16, credentials: ProxyCredentials?, checkURL: URL,
        expectedResponse: ExpectedResponse = .noContent, deadline: MonotonicInstant
    ) {
        self.deadline = deadline
        self.proxyKind = proxyKind
        self.proxyHost = proxyHost
        self.proxyPort = proxyPort
        self.credentials = credentials
        self.checkURL = checkURL
        self.expectedResponse = expectedResponse
    }
}

/// Итог проверочного запроса. Из системной ошибки остаётся только код (R-26).
public enum ProbeOutcome: Sendable, Equatable {
    case success
    case failure(reason: CheckFailureReason, systemErrorCode: Int32?)
}

/// Допуск проверки к началу соединения (R-12; FR-027, FR-028, FR-069).
/// Проверка действительна, пока процесс не вышел из `Running`, а для
/// стартовой проверки — ещё и пока не кончилось стартовое окно. Решение и сам
/// старт соединения исключают друг друга с отзывом допуска: соединение либо
/// начато целиком до отзыва — тогда его закроет отмена запроса, — либо не
/// начинается вовсе.
///
/// Допуск читает часы один раз и передаёт это чтение в `start`: по нему же
/// проба сверяет срок проверки. Граница стартового окна и срок оцениваются
/// одним моментом, и между двумя сверками время не идёт.
public struct CheckPermit: Sendable {
    private let admission: @Sendable (_ start: (_ now: MonotonicInstant?) -> Void) -> Bool

    public init(_ admission: @escaping @Sendable (_ start: (_ now: MonotonicInstant?) -> Void) -> Bool) {
        self.admission = admission
    }

    /// Допуск без условий: для пробы вне планировщика. Часов у него нет.
    public static let unrestricted = CheckPermit { start in
        start(nil)
        return true
    }

    /// Вызывает `start`, если проверка ещё действительна. Возвращает, вызван ли он.
    /// `start` получает момент, по которому допуск принял решение, — `nil`,
    /// если у допуска нет часов, — и только начинает соединение: не ждёт и не
    /// вызывает код приложения.
    public func admit(_ start: (_ now: MonotonicInstant?) -> Void) -> Bool {
        admission(start)
    }
}

/// Порт пробы соединения. Запрос идёт только через указанный прокси;
/// соединение начинается только через допуск `permit`; отмена задачи отменяет
/// запрос (R-12).
public protocol ConnectivityProbe: Sendable {
    func check(_ request: ProbeRequest, permit: CheckPermit) async -> ProbeOutcome
}
