import Foundation

// Собственное сообщение приложения (FR-037, R-26, data-model.md `DiagnosticMessage`).
//
// Сообщение — значение закрытого перечня; у каждого вида свой набор полей
// строго заданных типов. Поля свободного текста нет, поэтому текст системной
// ошибки, содержимое конфигурации и значения переменных окружения попасть в
// сообщение не могут по построению. Тексты — в `MessageCatalogue`.

// MARK: - Типы полей (FR-037)

/// Числовой IP-адрес. Другой текст значением этого типа стать не может.
public struct IPAddress: Sendable, Hashable {
    public let text: String

    public init?(_ text: String) {
        guard Self.isIPv4(text) || Self.isIPv6(text) else { return nil }
        self.text = text
    }

    private static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard (1...3).contains(part.count), part.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
            return (UInt16(part) ?? 256) <= 255
        }
    }

    /// Форма адреса IPv6: шестнадцатеричные группы через двоеточие, не более
    /// одного сокращения `::`. Адрес с зоной и адрес со вложенным IPv4 не принимаются.
    private static func isIPv6(_ text: String) -> Bool {
        guard text.utf8.count <= 39, text.contains(":") else { return false }
        let halves = text.components(separatedBy: "::")
        guard halves.count <= 2 else { return false }
        var groupCount = 0
        for half in halves where !half.isEmpty {
            for group in half.split(separator: ":", omittingEmptySubsequences: false) {
                guard (1...4).contains(group.count), group.utf8.allSatisfy(Self.isHexDigit) else { return false }
                groupCount += 1
            }
        }
        return halves.count == 2 ? groupCount <= 7 : groupCount == 8
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }
}

/// Доменное имя: буквы, цифры, дефис и точки, не длиннее 253 символов.
public struct DomainName: Sendable, Hashable {
    public let text: String

    public init?(_ text: String) {
        guard (1...253).contains(text.utf8.count) else { return nil }
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        let valid = labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
            }
        }
        guard valid else { return nil }
        self.text = text
    }
}

/// Полный путь файла.
public struct FilePath: Sendable, Hashable {
    public let text: String

    public init?(_ text: String) {
        guard text.hasPrefix("/") else { return nil }
        self.text = text
    }
}

/// Категория системной ошибки: её приложение определяет по источнику ошибки.
public enum SystemErrorCategory: Sendable, Hashable, CaseIterable {
    case posix
    case cocoa
    case mach
    case osStatus
    case urlLoading
}

/// Что берётся из системной ошибки: категория и числовой код. Описание,
/// дополнительные сведения и вложенные ошибки не читаются (R-26).
public struct SystemErrorInfo: Sendable, Hashable {
    public var category: SystemErrorCategory
    public var code: Int32

    public init(category: SystemErrorCategory, code: Int32) {
        self.category = category
        self.code = code
    }

    /// `nil`, если источник ошибки приложению не известен или кода нет:
    /// тогда используется общее сообщение без полей.
    public init?(_ error: any Error) {
        let bridged = error as NSError
        let category: SystemErrorCategory
        switch bridged.domain {
        case NSPOSIXErrorDomain: category = .posix
        case NSCocoaErrorDomain: category = .cocoa
        case NSMachErrorDomain: category = .mach
        case NSOSStatusErrorDomain: category = .osStatus
        case NSURLErrorDomain: category = .urlLoading
        default: return nil
        }
        guard let code = Int32(exactly: bridged.code) else { return nil }
        self.init(category: category, code: code)
    }
}

/// Чем завершился процесс.
public enum ProcessExitCause: Sendable, Hashable {
    case exitCode(Int32)
    case signal(Int32)
}

/// IP-адрес и порт.
public struct SocketEndpoint: Sendable, Hashable {
    public var address: IPAddress
    public var port: UInt16

    public init(address: IPAddress, port: UInt16) {
        self.address = address
        self.port = port
    }
}

/// Прокси: вид и адрес. Вид в тексте сообщения — часть заранее определённого текста.
public struct ProxyReference: Sendable, Hashable {
    public var kind: ProxyKind
    public var endpoint: SocketEndpoint

    public init(kind: ProxyKind, endpoint: SocketEndpoint) {
        self.kind = kind
        self.endpoint = endpoint
    }
}

/// Имя хоста и порт адреса проверки соединения. Путь, параметры и учётные
/// данные адреса в сообщение не входят (R-26).
public struct CheckTarget: Sendable, Hashable {
    public var host: DomainName
    public var port: UInt16

    public init(host: DomainName, port: UInt16) {
        self.host = host
        self.port = port
    }

    /// Берёт из адреса проверки только имя хоста и порт.
    public init?(checkURL: URL) {
        guard let host = checkURL.host(percentEncoded: false).flatMap(DomainName.init) else { return nil }
        let port: UInt16
        if let explicit = checkURL.port {
            guard let value = UInt16(exactly: explicit) else { return nil }
            port = value
        } else {
            port = 443
        }
        self.init(host: host, port: port)
    }
}

// MARK: - Отказ проверки конфигурации

/// Виды отказа проверки конфигурации (data-model.md `ConfigRefusal`), кроме
/// отказов предварительной проверки: у них собственные виды сообщений.
public enum ConfigRefusalKind: Sendable, Hashable, CaseIterable {
    // Файл
    case fileMissingOrUnreadable
    case notRegularFile
    case foreignOwner
    case accessibleByGroupOrOthers
    case hasACL
    case tooLarge
    case changedWhileReading
    case changedAfterCheckRepeatedly
    // Строки
    case quotedValue
    case commentInValue
    case lineContinuation
    case malformedLine
    case emptyValue
    case malformedSectionHeader
    case duplicateKey
    case invalidCharacter
    case keyOutsideSection
    case interpolationInValue
    // Состав
    case unsupportedSection
    case unsupportedKey
    /// В секции нет обязательного ключа: `PrivateKey`, `PublicKey`, `Target` или `ListenPort`.
    case requiredKeyMissing
    case interfaceSectionCount
    case missingPeer
    case missingProxy
    case invalidLinkedFile
    // Адрес
    case bindAddressMissing
    case bindAddressNotAllowed
    case bindAddressMalformed
    // Окружение
    case environmentReferenceNotAllowed
    case reservedVariableName
    case variableNotSet
}

/// Известные секции конфигурации (contracts/config-subset.md). Имя неизвестной
/// секции в сообщение не входит.
public enum ConfigSection: Sendable, Hashable, CaseIterable {
    case interface
    case peer
    case socks5
    case http
    case sni
    case tcpClientTunnel
    case udpProxyTunnel
    case tcpServerTunnel
    case resolve
}

/// Известные ключи конфигурации (contracts/config-subset.md). Имя неизвестного
/// ключа в сообщение не входит.
public enum ConfigKey: Sendable, Hashable, CaseIterable {
    case wgConfig
    case privateKey
    case publicKey
    case bindAddress
    case username
    case password
    case tunnelDomains
    case logDomains
    case target
    case inactivityTimeout
    case listenPort
    case resolveStrategy
    case certFile
    case keyFile
}

// MARK: - Поля видов сообщений

public struct ConnectivityFailureDetails: Sendable, Hashable {
    public var proxy: ProxyReference
    public var target: CheckTarget?
    public var error: SystemErrorInfo?

    public init(proxy: ProxyReference, target: CheckTarget?, error: SystemErrorInfo?) {
        self.proxy = proxy
        self.target = target
        self.error = error
    }
}

public struct LaunchFailureDetails: Sendable, Hashable {
    public var executable: FilePath
    public var error: SystemErrorInfo

    public init(executable: FilePath, error: SystemErrorInfo) {
        self.executable = executable
        self.error = error
    }
}

public struct SingleInstanceFailureDetails: Sendable, Hashable {
    public var lockFile: FilePath
    public var error: SystemErrorInfo

    public init(lockFile: FilePath, error: SystemErrorInfo) {
        self.lockFile = lockFile
        self.error = error
    }
}

public struct ConfigRefusalDetails: Sendable, Hashable {
    public var file: FilePath
    public var section: ConfigSection?
    public var key: ConfigKey?
    public var endpoint: SocketEndpoint?

    public init(file: FilePath, section: ConfigSection?, key: ConfigKey?, endpoint: SocketEndpoint?) {
        self.file = file
        self.section = section
        self.key = key
        self.endpoint = endpoint
    }
}

public struct PreflightRejectionDetails: Sendable, Hashable {
    public var configFile: FilePath
    public var cause: ProcessExitCause

    public init(configFile: FilePath, cause: ProcessExitCause) {
        self.configFile = configFile
        self.cause = cause
    }
}

// MARK: - Сообщение

/// Закрытый перечень собственных сообщений приложения (contracts/ui.md).
/// Значение `nil` на месте полей даёт общее сообщение того же вида без полей.
public enum DiagnosticMessage: Sendable, Hashable {
    /// Неудачная проверка соединения (FR-052).
    case connectivityCheckFailed(reason: CheckFailureReason, details: ConnectivityFailureDetails?)
    /// Ошибка запуска процесса (FR-055).
    case launchFailed(LaunchFailureDetails?)
    /// Аварийное завершение процесса (FR-021).
    case processCrashed(ProcessExitCause?)
    /// Остановка не удалась (FR-057).
    case stopFailed
    /// Прежний процесс не удаётся проверить (R-08).
    case previousProcessUnverifiable
    /// Системная ошибка при проверке единственности экземпляра (FR-042, R-09).
    case singleInstanceCheckFailed(SingleInstanceFailureDetails?)
    /// Учётные данные прокси восстановленного процесса не получены (R-08).
    case proxyCredentialsNotRecovered(ProxyReference?)
    /// Адрес прокси недоступен (FR-016, FR-058).
    case proxyAddressUnavailable([SocketEndpoint])
    /// Отказ проверки конфигурации (FR-016 — FR-018, FR-063 — FR-065).
    case configurationRefused(kind: ConfigRefusalKind, details: ConfigRefusalDetails?)
    /// Предварительная проверка wireproxy пройдена (R-03).
    case configurationValidated
    /// Снимок не принят предварительной проверкой wireproxy (R-03).
    case configurationRejected(PreflightRejectionDetails?)
    /// Предварительная проверка не завершилась за 10 секунд (R-06).
    case configurationCheckTimedOut(configFile: FilePath?)
    /// Процесс предварительной проверки не удалось запустить (FR-016).
    case configurationCheckNotStarted(LaunchFailureDetails?)
    /// Буфер вывода процесса меньше запрошенного (R-07).
    case outputBufferSmallerThanRequested

    /// Вид сообщения без полей.
    public enum Kind: Sendable, Hashable, CaseIterable {
        case connectivityCheckFailed
        case launchFailed
        case processCrashed
        case stopFailed
        case previousProcessUnverifiable
        case singleInstanceCheckFailed
        case proxyCredentialsNotRecovered
        case proxyAddressUnavailable
        case configurationRefused
        case configurationValidated
        case configurationRejected
        case configurationCheckTimedOut
        case configurationCheckNotStarted
        case outputBufferSmallerThanRequested
    }

    public var kind: Kind {
        switch self {
        case .connectivityCheckFailed: .connectivityCheckFailed
        case .launchFailed: .launchFailed
        case .processCrashed: .processCrashed
        case .stopFailed: .stopFailed
        case .previousProcessUnverifiable: .previousProcessUnverifiable
        case .singleInstanceCheckFailed: .singleInstanceCheckFailed
        case .proxyCredentialsNotRecovered: .proxyCredentialsNotRecovered
        case .proxyAddressUnavailable: .proxyAddressUnavailable
        case .configurationRefused: .configurationRefused
        case .configurationValidated: .configurationValidated
        case .configurationRejected: .configurationRejected
        case .configurationCheckTimedOut: .configurationCheckTimedOut
        case .configurationCheckNotStarted: .configurationCheckNotStarted
        case .outputBufferSmallerThanRequested: .outputBufferSmallerThanRequested
        }
    }
}
