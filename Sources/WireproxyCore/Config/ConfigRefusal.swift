/// Отказ проверки конфигурации (data-model.md `ConfigRefusal`,
/// contracts/config-subset.md): вид отказа, файл и, где применимо, известная
/// секция, известный ключ и адрес. Содержимого конфигурации и номера строки
/// в отказе нет (FR-037).
public struct ConfigRefusal: Error, Sendable, Hashable {
    public var kind: ConfigRefusalKind
    /// Путь файла, как он задан в настройках или в ключе `WGConfig`.
    public var file: String
    public var section: ConfigSection?
    public var key: ConfigKey?
    public var endpoint: SocketEndpoint?

    public init(
        _ kind: ConfigRefusalKind, file: String, section: ConfigSection? = nil, key: ConfigKey? = nil,
        endpoint: SocketEndpoint? = nil
    ) {
        self.kind = kind
        self.file = file
        self.section = section
        self.key = key
        self.endpoint = endpoint
    }

    /// Отказ группы «Файл», который определило чтение (R-05).
    public init(_ failure: ConfigFileFailure, file: String) {
        let kind: ConfigRefusalKind =
            switch failure {
            case .missingOrUnreadable: .fileMissingOrUnreadable
            case .notRegularFile: .notRegularFile
            case .foreignOwner: .foreignOwner
            case .accessibleByGroupOrOthers: .accessibleByGroupOrOthers
            case .hasACL: .hasACL
            case .tooLarge: .tooLarge
            case .changedWhileReading: .changedWhileReading
            }
        self.init(kind, file: file)
    }

    /// Собственное сообщение приложения об этом отказе (R-26). Если путь не
    /// полный, сообщение остаётся общим, без полей.
    public var message: DiagnosticMessage {
        .configurationRefused(
            kind: kind,
            details: FilePath(file).map { ConfigRefusalDetails(file: $0, section: section, key: key, endpoint: endpoint) })
    }
}
