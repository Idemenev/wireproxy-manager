import Foundation

/// Содержимое фактически открытого файла конфигурации и его идентичность (R-05).
public struct ConfigFileContent: Sendable, Equatable {
    public var path: String
    public var device: UInt64
    public var inode: UInt64
    public var data: Data

    public init(path: String, device: UInt64, inode: UInt64, data: Data) {
        self.path = path
        self.device = device
        self.inode = inode
        self.data = data
    }
}

/// Отказы группы «Файл» из data-model.md `ConfigRefusal`, которые определяет чтение.
public enum ConfigFileFailure: Error, Sendable, Equatable {
    case missingOrUnreadable
    case notRegularFile
    case foreignOwner
    case accessibleByGroupOrOthers
    case hasACL
    case tooLarge
    case changedWhileReading
}

/// Порт чтения файла конфигурации. Файл открывается только на чтение;
/// проверки и чтение идут по одному дескриптору (R-05).
public protocol ConfigFileReader: Sendable {
    func read(path: String) -> Result<ConfigFileContent, ConfigFileFailure>
}
