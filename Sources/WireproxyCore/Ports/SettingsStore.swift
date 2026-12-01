/// Ключи настроек приложения (contracts/storage.md). Других значений в настройках нет.
public enum SettingsKey: String, Sendable, CaseIterable {
    case binaryPath
    case configPath
    case checkURL
}

/// Порт хранилища настроек (R-20). Значения — строки; секретов среди них нет.
public protocol SettingsStore: Sendable {
    func string(for key: SettingsKey) -> String?

    /// `nil` удаляет значение.
    func set(_ value: String?, for key: SettingsKey)
}
