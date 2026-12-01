/// Учётные данные прокси (data-model.md `ProxyEndpoint.credentials`). Только в памяти.
public enum ProxyCredentialsState: Sendable, Equatable {
    /// Прокси без имени и пароля.
    case none
    case present(ProxyCredentials)
    /// Процесс взят под управление, а названной переменной у него нет (R-08).
    case notRecovered
}

/// Имена служебных переменных окружения процесса с именем и паролем прокси
/// (data-model.md `ProxyEndpoint.credentialVariables`). Переменная есть,
/// только если у секции есть соответствующий ключ.
public struct ProxyCredentialVariables: Sendable, Hashable {
    public var username: String?
    public var password: String?

    public init(username: String?, password: String?) {
        self.username = username
        self.password = password
    }
}

/// Прокси: секция `[http]` или `[Socks5]` (data-model.md `ProxyEndpoint`).
public struct ProxyEndpoint: Sendable, Equatable {
    public var kind: ProxyKind
    /// Числовой адрес loopback из `BindAddress`.
    public var host: String
    public var port: UInt16
    public var credentials: ProxyCredentialsState
    /// `nil`, если у секции нет ни имени, ни пароля.
    public var credentialVariables: ProxyCredentialVariables?

    public init(
        kind: ProxyKind, host: String, port: UInt16, credentials: ProxyCredentialsState,
        credentialVariables: ProxyCredentialVariables?
    ) {
        self.kind = kind
        self.host = host
        self.port = port
        self.credentials = credentials
        self.credentialVariables = credentialVariables
    }
}
