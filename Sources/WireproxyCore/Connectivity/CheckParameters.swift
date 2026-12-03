import Foundation

/// Параметры проверки соединения работающего экземпляра (R-12, FR-067).
public enum CheckParameters {
    /// Проверочный запрос через этот прокси: адрес и учётные данные работающего
    /// экземпляра. Для адреса проверки по умолчанию успешен только код 204,
    /// для адреса пользователя — любой код 2xx (FR-022).
    public static func request(for endpoint: ProxyEndpoint, checkURL: URL, deadline: MonotonicInstant) -> ProbeRequest {
        var credentials: ProxyCredentials?
        if case .present(let value) = endpoint.credentials { credentials = value }
        return ProbeRequest(
            proxyKind: endpoint.kind, proxyHost: endpoint.host, proxyPort: endpoint.port, credentials: credentials, checkURL: checkURL,
            expectedResponse: checkURL == Settings.defaultCheckURL ? .noContent : .anySuccess, deadline: deadline)
    }

    /// Учётные данные прокси восстановленного процесса из окружения самого
    /// процесса, по именам служебных переменных из записи экземпляра (R-08).
    /// Вызывается только при итоге проверки принадлежности «свой». Если
    /// названной переменной у процесса нет, учётные данные не восстановлены:
    /// прокси не проверяется до перезапуска процесса (FR-073).
    public static func recoveredCredentials(of proxy: InstanceRecord.Proxy, from environment: [String: String]) -> ProxyCredentialsState {
        guard proxy.usernameVariable != nil || proxy.passwordVariable != nil else { return .none }
        var credentials = ProxyCredentials(username: "", password: "")
        if let name = proxy.usernameVariable {
            guard let value = environment[name] else { return .notRecovered }
            credentials.username = value
        }
        if let name = proxy.passwordVariable {
            guard let value = environment[name] else { return .notRecovered }
            credentials.password = value
        }
        return .present(credentials)
    }

    /// Узел адреса проверки в том виде, в каком он уходит прокси и в заголовок
    /// `Host`: раскодированный, адрес IPv6 — без квадратных скобок. `nil` —
    /// такой узел в запрос подставлять нельзя (R-20): раскодирование могло
    /// дать пробел, перевод строки либо иной знак, меняющий запрос.
    /// Допустимы имя длиной до 253 байт из латинских букв, цифр, `-`, `.` и
    /// `_`, адрес IPv4 и числовой адрес IPv6. К DNS проверка не обращается.
    /// Порт адреса проверки: явно указанный — от 1 до 65535, ведущие нули
    /// допустимы; без порта — 443; `nil` — порт указан, но недопустим. Явный
    /// порт берётся из текста адреса: порт, не помещающийся в число, `URL.port`
    /// отдаёт как `nil` — как будто порта нет (FR-044).
    public static func requestPort(of url: URL) -> UInt16? {
        let text = url.absoluteString
        guard let components = URLComponents(string: text) else { return nil }
        guard let range = components.rangeOfPort else { return 443 }
        var value = 0
        for byte in text[range].utf8 {
            guard (0x30...0x39).contains(byte) else { return nil }
            // Значение больше 65535 отклоняется сразу: переполнения нет при любой длине.
            value = value * 10 + Int(byte - 0x30)
            guard value <= 65535 else { return nil }
        }
        return value >= 1 ? UInt16(value) : nil
    }

    public static func requestHost(of url: URL) -> String? {
        guard var host = url.host(percentEncoded: false) else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard (1...253).contains(host.utf8.count) else { return nil }
        if host.contains(":") {
            // Двоеточие — только в числовом адресе IPv6, без имени зоны; разбор без обращения к сети.
            var address = in6_addr()
            let isNumeric = host.utf8.allSatisfy { byte in
                (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte) || byte == 0x3A || byte == 0x2E
            }
            return isNumeric && inet_pton(AF_INET6, host, &address) == 1 ? host : nil
        }
        let isName = host.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x2D || byte == 0x2E
                || byte == 0x5F
        }
        return isName ? host : nil
    }
}
