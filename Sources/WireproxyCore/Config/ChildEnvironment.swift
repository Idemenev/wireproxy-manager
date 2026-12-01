/// Окружение процесса wireproxy (R-06, contracts/process-launch.md, «Окружение»).
public enum ChildEnvironment {
    /// Служебная переменная приватного ключа, заданного ссылкой на окружение.
    public static let privateKeyVariable = "WIREPROXY_MANAGER_PRIVATE_KEY"

    public enum CredentialField: Sendable {
        case username
        case password
    }

    /// Итог построения окружения.
    public struct Resolved: Sendable, Equatable {
        /// Конфигурация для снимка: ссылки пользователя и учётные данные
        /// прокси заменены ссылками на служебные переменные.
        public var config: ParsedConfig
        /// Служебные переменные с фактическими значениями.
        public var environment: [String: String]
        public var proxies: [ProxyEndpoint]
    }

    /// Служебная переменная имени или пароля секции прокси; `ordinal` — номер секции этого вида, с 1.
    public static func credentialVariable(_ field: CredentialField, of kind: ProxyKind, ordinal: Int) -> String {
        let section = kind == .http ? "HTTP" : "SOCKS5"
        let name = field == .username ? "USERNAME" : "PASSWORD"
        return "WIREPROXY_MANAGER_\(section)_\(name)_\(ordinal)"
    }

    /// Строит окружение процесса и заменяет в конфигурации ссылки пользователя
    /// и учётные данные прокси ссылками на служебные переменные.
    ///
    /// Окружение приложения передаётся значением: значения переменных
    /// снимаются один раз. В результат попадают только служебные имена.
    public static func resolve(_ config: ParsedConfig, applicationEnvironment: [String: String]) throws(ConfigRefusal) -> Resolved {
        var resolved = Resolved(config: config, environment: [:], proxies: [])

        /// Значение ключа: записанное в файле либо снятое из переменной.
        /// `own` — служебная переменная этого ключа: в собственном снимке
        /// приложения ссылка стоит именно на неё.
        func value(of entry: ConfigEntry, in section: ConfigSectionContent, own: String) throws(ConfigRefusal) -> String {
            switch entry.value {
            case .literal(let value):
                return value
            case .environmentReference(let name):
                guard name == own || !name.uppercased().hasPrefix("WIREPROXY_") else {
                    throw ConfigRefusal(.reservedVariableName, file: section.file, section: section.kind, key: entry.key)
                }
                guard let value = applicationEnvironment[name], !value.isEmpty else {
                    throw ConfigRefusal(.variableNotSet, file: section.file, section: section.kind, key: entry.key)
                }
                return value
            }
        }

        /// Ссылка вне трёх разрешённых ключей.
        func refuseReference(_ entry: ConfigEntry, in section: ConfigSectionContent) throws(ConfigRefusal) {
            if case .environmentReference = entry.value {
                throw ConfigRefusal(.environmentReferenceNotAllowed, file: section.file, section: section.kind, key: entry.key)
            }
        }

        for (index, entry) in config.interface.entries.enumerated() {
            guard entry.key == .privateKey else {
                try refuseReference(entry, in: config.interface)
                continue
            }
            // Приватный ключ, заданный значением, остаётся в снимке значением.
            guard case .environmentReference = entry.value else { continue }
            resolved.environment[privateKeyVariable] = try value(of: entry, in: config.interface, own: privateKeyVariable)
            resolved.config.interface.entries[index].value = .environmentReference(privateKeyVariable)
        }
        for peer in config.peers {
            for entry in peer.entries { try refuseReference(entry, in: peer) }
        }

        var ordinals: [ProxyKind: Int] = [:]
        for (sectionIndex, section) in config.services.enumerated() {
            let kind: ProxyKind? = section.kind == .http ? .http : section.kind == .socks5 ? .socks5 : nil
            guard let kind else {
                for entry in section.entries { try refuseReference(entry, in: section) }
                continue
            }
            let ordinal = ordinals[kind, default: 0] + 1
            ordinals[kind] = ordinal

            var username: String?
            var password: String?
            var variables = ProxyCredentialVariables(username: nil, password: nil)
            for (entryIndex, entry) in section.entries.enumerated() {
                guard entry.key == .username || entry.key == .password else {
                    try refuseReference(entry, in: section)
                    continue
                }
                // Имя и пароль прокси — всегда служебной ссылкой, даже если заданы значением.
                let field: CredentialField = entry.key == .username ? .username : .password
                let variable = credentialVariable(field, of: kind, ordinal: ordinal)
                let actual = try value(of: entry, in: section, own: variable)
                resolved.environment[variable] = actual
                resolved.config.services[sectionIndex].entries[entryIndex].value = .environmentReference(variable)
                if field == .username {
                    (username, variables.username) = (actual, variable)
                } else {
                    (password, variables.password) = (actual, variable)
                }
            }
            let hasCredentials = username != nil || password != nil
            resolved.proxies.append(
                ProxyEndpoint(
                    kind: kind, host: section.bindAddress?.host ?? "", port: section.bindAddress?.port ?? 0,
                    credentials: hasCredentials
                        ? .present(ProxyCredentials(username: username ?? "", password: password ?? "")) : .none,
                    credentialVariables: hasCredentials ? variables : nil))
        }
        return resolved
    }
}
