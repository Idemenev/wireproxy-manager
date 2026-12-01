import Foundation

/// Значение ключа конфигурации.
public enum ConfigValue: Sendable, Hashable {
    /// Значение как записано в файле.
    case literal(String)
    /// Ссылка на переменную окружения `$ИМЯ`; хранится имя.
    case environmentReference(String)
}

/// Строка ключа.
public struct ConfigEntry: Sendable, Hashable {
    /// Имя ключа: у сервисов — в принятом написании, у `[Interface]` и `[Peer]` — как в файле.
    public var name: String
    /// Известный ключ либо `nil`.
    public var key: ConfigKey?
    public var value: ConfigValue

    public init(name: String, key: ConfigKey?, value: ConfigValue) {
        self.name = name
        self.key = key
        self.value = value
    }
}

/// Секция конфигурации.
public struct ConfigSectionContent: Sendable, Hashable {
    public var kind: ConfigSection
    /// Файл, из которого секция прочитана.
    public var file: String
    public var entries: [ConfigEntry]
    /// Адрес прослушивания секции локального сервиса.
    public var bindAddress: BindAddress?

    public init(kind: ConfigSection, file: String, entries: [ConfigEntry] = [], bindAddress: BindAddress? = nil) {
        self.kind = kind
        self.file = file
        self.entries = entries
        self.bindAddress = bindAddress
    }
}

/// Разобранный файл: основной либо связанный.
public struct ParsedConfigFile: Sendable, Hashable {
    public var path: String
    /// Значение ключа `WGConfig` основного файла.
    public var linkedFile: String?
    public var sections: [ConfigSectionContent]
}

/// Разобранная конфигурация: секции основного и связанного файлов вместе.
public struct ParsedConfig: Sendable, Hashable {
    public var interface: ConfigSectionContent
    public var peers: [ConfigSectionContent]
    /// Остальные секции в исходном порядке.
    public var services: [ConfigSectionContent]

    public init(interface: ConfigSectionContent, peers: [ConfigSectionContent], services: [ConfigSectionContent]) {
        self.interface = interface
        self.peers = peers
        self.services = services
    }
}

extension ConfigSection {
    /// Имя секции в принятом написании (contracts/config-subset.md).
    public var canonicalName: String {
        switch self {
        case .interface: "Interface"
        case .peer: "Peer"
        case .socks5: "Socks5"
        case .http: "http"
        case .sni: "SNI"
        case .tcpClientTunnel: "TCPClientTunnel"
        case .udpProxyTunnel: "UDPProxyTunnel"
        case .tcpServerTunnel: "TCPServerTunnel"
        case .resolve: "Resolve"
        }
    }

    /// Ключи, допустимые в секции сервиса или `[Resolve]`. В `[Interface]` и
    /// `[Peer]` ключи не перечисляются: допустим любой ключ правильной формы.
    var allowedKeys: [ConfigKey] {
        switch self {
        case .interface, .peer: []
        case .socks5, .http: [.bindAddress, .username, .password, .tunnelDomains, .logDomains]
        case .sni: [.bindAddress, .tunnelDomains, .logDomains]
        case .tcpClientTunnel: [.bindAddress, .target]
        case .udpProxyTunnel: [.bindAddress, .target, .inactivityTimeout]
        case .tcpServerTunnel: [.listenPort, .target]
        case .resolve: [.resolveStrategy]
        }
    }

    /// Секция локального сервиса: слушает адрес из ключа `BindAddress`.
    var requiresBindAddress: Bool { allowedKeys.contains(.bindAddress) }

    /// Обязательные ключи секции, кроме `BindAddress`, в порядке перечня
    /// контракта. Наличие проверяет приложение: эталонная сборка в режиме
    /// `-n` конфигурацию без `Target` принимает.
    var requiredKeys: [ConfigKey] {
        switch self {
        case .interface: [.privateKey]
        case .peer: [.publicKey]
        case .tcpClientTunnel, .udpProxyTunnel: [.target]
        case .tcpServerTunnel: [.listenPort, .target]
        case .socks5, .http, .sni, .resolve: []
        }
    }
}

extension ConfigKey {
    /// Имя ключа в принятом написании (contracts/config-subset.md).
    public var canonicalName: String {
        switch self {
        case .wgConfig: "WGConfig"
        case .privateKey: "PrivateKey"
        case .publicKey: "PublicKey"
        case .bindAddress: "BindAddress"
        case .username: "Username"
        case .password: "Password"
        case .tunnelDomains: "TunnelDomains"
        case .logDomains: "LogDomains"
        case .target: "Target"
        case .inactivityTimeout: "InactivityTimeout"
        case .listenPort: "ListenPort"
        case .resolveStrategy: "ResolveStrategy"
        case .certFile: "CertFile"
        case .keyFile: "KeyFile"
        }
    }
}

/// Разбор строгого подмножества конфигураций (R-04, contracts/config-subset.md).
///
/// Всё, что не описано контрактом как допустимое, даёт отказ. Значения, кроме
/// `BindAddress` и ссылок на окружение, не трактуются. Переменные окружения
/// разбор не читает: это делает построение окружения процесса.
public enum ConfigSubsetParser {
    public enum Mode: Sendable {
        /// Основной файл пользователя.
        case userFile
        /// Связанный файл `WGConfig`.
        case linkedFile
        /// Канонический снимок: ссылки на служебные переменные — на своих местах.
        case snapshot
    }

    public static func parse(_ data: Data, path: String, mode: Mode = .userFile) throws(ConfigRefusal) -> ParsedConfigFile {
        var bytes = data[...]
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }

        var file = ParsedConfigFile(path: path, linkedFile: nil, sections: [])
        var current: ConfigSectionContent?
        /// Имена ключей текущей секции в нижнем регистре.
        var seen: Set<String> = []
        /// Сколько секций каждого вида уже открыто: номер секции прокси.
        var ordinals: [ConfigSection: Int] = [:]

        for rawLine in bytes.split(separator: 0x0A, omittingEmptySubsequences: false) {
            var line = rawLine
            if line.last == 0x0D { line = line.dropLast() }
            while let first = line.first, first == 0x20 || first == 0x09 { line = line.dropFirst() }
            while let last = line.last, last == 0x20 || last == 0x09 { line = line.dropLast() }
            guard let first = line.first else { continue }
            if first == UInt8(ascii: "#") || first == UInt8(ascii: ";") { continue }

            let section = current?.kind
            guard line.allSatisfy({ (0x20...0x7E).contains($0) }) else {
                throw ConfigRefusal(.invalidCharacter, file: path, section: section)
            }
            if line.last == UInt8(ascii: "\\") { throw ConfigRefusal(.lineContinuation, file: path, section: section) }
            let text = String(decoding: line, as: UTF8.self)

            if first == UInt8(ascii: "[") {
                if let finished = current { file.sections.append(try closed(finished)) }
                let name = text.dropFirst().dropLast()
                guard text.hasSuffix("]"), !name.isEmpty, name.utf8.allSatisfy({ isLetter($0) || isDigit($0) }) else {
                    throw ConfigRefusal(.malformedSectionHeader, file: path)
                }
                guard let kind = ConfigSection.allCases.first(where: { $0.canonicalName.lowercased() == name.lowercased() }) else {
                    throw ConfigRefusal(.unsupportedSection, file: path)
                }
                if mode == .linkedFile, kind != .interface, kind != .peer {
                    throw ConfigRefusal(.invalidLinkedFile, file: path, section: kind)
                }
                current = ConfigSectionContent(kind: kind, file: path)
                seen = []
                ordinals[kind, default: 0] += 1
                continue
            }

            guard let equals = text.firstIndex(of: "=") else { throw ConfigRefusal(.malformedLine, file: path, section: section) }
            let name = text[..<equals].trimmingCharacters(in: .whitespaces)
            let value = text[text.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard let nameStart = name.utf8.first, isLetter(nameStart),
                name.utf8.allSatisfy({ isLetter($0) || isDigit($0) || $0 == UInt8(ascii: "_") })
            else { throw ConfigRefusal(.malformedLine, file: path, section: section) }
            let lowered = name.lowercased()

            guard var open = current else {
                // До первой секции допустим только ключ `WGConfig` основного файла.
                let key: ConfigKey? = lowered == "wgconfig" ? .wgConfig : nil
                guard mode == .userFile, key != nil else { throw ConfigRefusal(.keyOutsideSection, file: path, key: key) }
                guard file.linkedFile == nil else { throw ConfigRefusal(.duplicateKey, file: path, key: key) }
                try checkValue(value, file: path, section: nil, key: key)
                guard !value.hasPrefix("$") else { throw ConfigRefusal(.environmentReferenceNotAllowed, file: path, key: key) }
                // Полный путь либо имя файла без каталога.
                guard value.hasPrefix("/") || !value.contains("/") else { throw ConfigRefusal(.invalidLinkedFile, file: path, key: key) }
                file.linkedFile = value
                continue
            }

            // Известный ключ: у сервисов — из перечня секции, у `[Interface]` и `[Peer]` — только ключ с ключевым материалом.
            let known = ConfigKey.allCases.first { $0.canonicalName.lowercased() == lowered }
            // `WGConfig` допустим только до первой секции основного файла — ни в
            // одной секции, включая `[Interface]` и `[Peer]`, где ключи не перечисляются.
            if known == .wgConfig {
                throw ConfigRefusal(.unsupportedKey, file: path, section: open.kind, key: known)
            }
            let key: ConfigKey?
            let entryName: String
            switch open.kind {
            case .interface:
                (key, entryName) = (known == .privateKey ? known : nil, name)
            case .peer:
                (key, entryName) = (known == .publicKey ? known : nil, name)
            default:
                guard let known, open.kind.allowedKeys.contains(known) else {
                    throw ConfigRefusal(.unsupportedKey, file: path, section: open.kind, key: known)
                }
                (key, entryName) = (known, known.canonicalName)
            }
            let mayRepeat = key == .tunnelDomains
            guard mayRepeat || seen.insert(lowered).inserted else {
                throw ConfigRefusal(.duplicateKey, file: path, section: open.kind, key: key)
            }
            try checkValue(value, file: path, section: open.kind, key: key)

            let entryValue: ConfigValue
            if value.hasPrefix("$") {
                let allowed =
                    (open.kind == .interface && key == .privateKey)
                    || ((open.kind == .http || open.kind == .socks5) && (key == .username || key == .password))
                let variable = String(value.dropFirst())
                guard allowed, let variableStart = variable.utf8.first, isLetter(variableStart) || variableStart == UInt8(ascii: "_"),
                    variable.utf8.allSatisfy({ isLetter($0) || isDigit($0) || $0 == UInt8(ascii: "_") })
                else { throw ConfigRefusal(.environmentReferenceNotAllowed, file: path, section: open.kind, key: key) }
                if variable.uppercased().hasPrefix("WIREPROXY_") {
                    // Имена на `WIREPROXY_` зарезервированы. В собственном снимке
                    // приложения допустима только служебная переменная этого ключа.
                    let own = serviceVariable(section: open.kind, key: key, ordinal: ordinals[open.kind] ?? 0)
                    guard mode == .snapshot, variable == own else {
                        throw ConfigRefusal(.reservedVariableName, file: path, section: open.kind, key: key)
                    }
                }
                entryValue = .environmentReference(variable)
            } else {
                entryValue = .literal(value)
            }

            if key == .bindAddress {
                switch BindAddress.parse(value) {
                case .success(let address):
                    open.bindAddress = address
                case .failure(.malformed):
                    throw ConfigRefusal(.bindAddressMalformed, file: path, section: open.kind, key: key)
                case .failure(.notAllowed(let endpoint)):
                    throw ConfigRefusal(.bindAddressNotAllowed, file: path, section: open.kind, key: key, endpoint: endpoint)
                case .failure(.environmentReference):
                    throw ConfigRefusal(.environmentReferenceNotAllowed, file: path, section: open.kind, key: key)
                }
            }
            open.entries.append(ConfigEntry(name: entryName, key: key, value: entryValue))
            current = open
        }
        if let finished = current { file.sections.append(try closed(finished)) }
        return file
    }

    /// Путь связанного файла: полный путь как есть, имя без каталога — рядом с основным файлом.
    public static func linkedFilePath(for file: ParsedConfigFile) -> String? {
        guard let linked = file.linkedFile else { return nil }
        if linked.hasPrefix("/") { return linked }
        let directory = file.path.lastIndex(of: "/").map { String(file.path[...$0]) } ?? ""
        return directory + linked
    }

    /// Собирает секции основного и связанного файлов и проверяет состав.
    public static func combine(main: ParsedConfigFile, linked: ParsedConfigFile?) throws(ConfigRefusal) -> ParsedConfig {
        var wireguard = main.sections.filter { $0.kind == .interface || $0.kind == .peer }
        var wireguardFile = main.path
        if main.linkedFile != nil {
            // При `WGConfig` секции `[Interface]` и `[Peer]` — только в связанном файле.
            if let own = wireguard.first {
                throw ConfigRefusal(.invalidLinkedFile, file: main.path, section: own.kind, key: .wgConfig)
            }
            guard let linked else { throw ConfigRefusal(.invalidLinkedFile, file: main.path, key: .wgConfig) }
            wireguard = linked.sections
            wireguardFile = linked.path
        }
        let interfaces = wireguard.filter { $0.kind == .interface }
        guard interfaces.count == 1 else { throw ConfigRefusal(.interfaceSectionCount, file: wireguardFile) }
        let peers = wireguard.filter { $0.kind == .peer }
        guard !peers.isEmpty else { throw ConfigRefusal(.missingPeer, file: wireguardFile) }

        let services = main.sections.filter { $0.kind != .interface && $0.kind != .peer }
        guard services.filter({ $0.kind == .resolve }).count <= 1 else {
            throw ConfigRefusal(.unsupportedSection, file: main.path, section: .resolve)
        }
        guard services.contains(where: { $0.kind == .http || $0.kind == .socks5 }) else {
            throw ConfigRefusal(.missingProxy, file: main.path)
        }
        return ParsedConfig(interface: interfaces[0], peers: peers, services: services)
    }

    /// Служебная переменная ключа, в котором допустима ссылка на окружение (R-06).
    private static func serviceVariable(section: ConfigSection, key: ConfigKey?, ordinal: Int) -> String? {
        switch (section, key) {
        case (.interface, .privateKey): ChildEnvironment.privateKeyVariable
        case (.http, .username): ChildEnvironment.credentialVariable(.username, of: .http, ordinal: ordinal)
        case (.http, .password): ChildEnvironment.credentialVariable(.password, of: .http, ordinal: ordinal)
        case (.socks5, .username): ChildEnvironment.credentialVariable(.username, of: .socks5, ordinal: ordinal)
        case (.socks5, .password): ChildEnvironment.credentialVariable(.password, of: .socks5, ordinal: ordinal)
        default: nil
        }
    }

    /// Правила значения, общие для всех ключей обоих файлов.
    private static func checkValue(_ value: String, file: String, section: ConfigSection?, key: ConfigKey?) throws(ConfigRefusal) {
        func refusal(_ kind: ConfigRefusalKind) -> ConfigRefusal { ConfigRefusal(kind, file: file, section: section, key: key) }
        guard let first = value.first else { throw refusal(.emptyValue) }
        if first == "\"" || first == "'" || first == "`" { throw refusal(.quotedValue) }
        if value.contains(";") || value.contains("#") { throw refusal(.commentInValue) }
        if value.contains("%(") { throw refusal(.interpolationInValue) }
    }

    /// Секция без обязательного ключа не принимается: без `BindAddress` — отказ
    /// группы адресов, без остальных — один вид отказа с секцией и именем ключа.
    private static func closed(_ section: ConfigSectionContent) throws(ConfigRefusal) -> ConfigSectionContent {
        if section.kind.requiresBindAddress, section.bindAddress == nil {
            throw ConfigRefusal(.bindAddressMissing, file: section.file, section: section.kind)
        }
        if let missing = section.kind.requiredKeys.first(where: { key in !section.entries.contains { $0.key == key } }) {
            throw ConfigRefusal(.requiredKeyMissing, file: section.file, section: section.kind, key: missing)
        }
        return section
    }

    private static func isLetter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
}
