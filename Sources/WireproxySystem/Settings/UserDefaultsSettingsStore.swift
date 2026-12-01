import Foundation
import WireproxyCore

/// Хранилище настроек в `UserDefaults` (R-20, contracts/storage.md): три
/// строковых значения, секретов среди них нет.
public final class UserDefaultsSettingsStore: SettingsStore, @unchecked Sendable {
    // `UserDefaults` потокобезопасен; другого состояния у хранилища нет.
    private let defaults: UserDefaults

    /// Домен настроек приложения.
    public init() {
        defaults = .standard
    }

    /// Отдельный домен настроек: для тестов и изолированных проверок.
    public init?(suiteName: String) {
        guard let defaults = UserDefaults(suiteName: suiteName) else { return nil }
        self.defaults = defaults
    }

    public func string(for key: SettingsKey) -> String? {
        defaults.string(forKey: key.rawValue)
    }

    public func set(_ value: String?, for key: SettingsKey) {
        if let value {
            defaults.set(value, forKey: key.rawValue)
        } else {
            defaults.removeObject(forKey: key.rawValue)
        }
    }
}
