import CryptoKit
import Foundation

/// Сведения о фактически открытом файле конфигурации (data-model.md
/// `ConfigSource`): по ним файл сверяется перед запуском (FR-064).
public struct ConfigSource: Sendable, Hashable {
    /// Путь, как он задан в настройках или в ключе `WGConfig`.
    public var path: String
    public var device: UInt64
    public var inode: UInt64
    /// SHA-256 прочитанного содержимого.
    public var contentDigest: String

    public init(path: String, device: UInt64, inode: UInt64, contentDigest: String) {
        self.path = path
        self.device = device
        self.inode = inode
        self.contentDigest = contentDigest
    }

    public init(_ content: ConfigFileContent) {
        self.init(
            path: content.path, device: content.device, inode: content.inode, contentDigest: ConfigSnapshot.sha256(content.data))
    }
}

/// Канонический снимок конфигурации (R-03, data-model.md `ConfigSnapshot`).
/// Существует только в памяти.
public struct ConfigSnapshot: Sendable, Equatable {
    /// Текст в канонической форме: его получает wireproxy через stdin.
    public let canonicalText: Data
    /// SHA-256 канонического текста.
    public let digest: String
    public let sources: [ConfigSource]
    /// Адреса прослушивания локальных сервисов с типом секции.
    public let listeners: [InstanceRecord.Listener]
    public let proxies: [ProxyEndpoint]
    /// Служебные переменные процесса с фактическими значениями.
    public let environment: [String: String]

    /// Формирует снимок из разобранных данных, а не копированием байтов файла.
    /// Окружение приложения передаётся значением: переменные читаются один раз.
    public static func build(
        _ config: ParsedConfig, sources: [ConfigSource], applicationEnvironment: [String: String]
    ) throws(ConfigRefusal) -> ConfigSnapshot {
        let resolved = try ChildEnvironment.resolve(config, applicationEnvironment: applicationEnvironment)

        // `[Interface]`, затем `[Peer]`, затем остальные секции — в исходном порядке.
        let sections = [resolved.config.interface] + resolved.config.peers + resolved.config.services
        let text = sections.map { section in
            let lines = section.entries.map { entry -> String in
                switch entry.value {
                case .environmentReference(let variable):
                    return "\(entry.name) = $\(variable)"
                case .literal(let value):
                    // Адрес прослушивания записывается в нормальной форме.
                    let written = entry.key == .bindAddress ? section.bindAddress?.normalized ?? value : value
                    return "\(entry.name) = \(written)"
                }
            }
            return (["[\(section.kind.canonicalName)]"] + lines).joined(separator: "\n") + "\n"
        }.joined(separator: "\n")
        let canonicalText = Data(text.utf8)

        let listeners = resolved.config.services.compactMap { section -> InstanceRecord.Listener? in
            guard let address = section.bindAddress, let kind = listenerKind(of: section.kind) else { return nil }
            return InstanceRecord.Listener(kind: kind, host: address.host, port: address.port)
        }
        return ConfigSnapshot(
            canonicalText: canonicalText, digest: sha256(canonicalText), sources: sources, listeners: listeners,
            proxies: resolved.proxies, environment: resolved.environment)
    }

    /// Адреса для проверки занятости (R-11): пробный сокет того же вида, что у сервиса.
    public var listenAddresses: [ListenAddress] {
        listeners.map { ListenAddress(host: $0.host, port: $0.port, transport: $0.kind == .udpProxyTunnel ? .udp : .tcp) }
    }

    /// Вид локального сервиса; у секций без адреса прослушивания его нет.
    private static func listenerKind(of section: ConfigSection) -> ListenerKind? {
        switch section {
        case .http: .http
        case .socks5: .socks5
        case .sni: .sni
        case .tcpClientTunnel: .tcpClientTunnel
        case .udpProxyTunnel: .udpProxyTunnel
        case .interface, .peer, .tcpServerTunnel, .resolve: nil
        }
    }

    /// SHA-256 в шестнадцатеричной записи строчными буквами.
    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
