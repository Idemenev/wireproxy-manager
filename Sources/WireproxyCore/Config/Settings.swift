import Foundation

/// Настройки приложения (data-model.md `Settings`). Секретов среди них нет.
public struct Settings: Sendable, Equatable {
    /// Сообщение окна настроек об отклонённом адресе проверки (FR-044).
    public static let checkURLRefusedMessage = "Address not accepted: an https URL is required. The previous address is kept."

    /// Адрес проверки по умолчанию (FR-022).
    public static let defaultCheckURL = URL(string: "https://www.gstatic.com/generate_204")!

    /// Путь исполняемого файла wireproxy; `nil`, пока пользователь его не задал (FR-004).
    public var binaryPath: String?
    /// Путь файла конфигурации; `nil`, пока пользователь его не задал (FR-004).
    public var configPath: String?
    /// Адрес проверки соединения: схема `https`, непустой хост (FR-044).
    public private(set) var checkURL: URL

    public init(binaryPath: String? = nil, configPath: String? = nil) {
        self.binaryPath = binaryPath
        self.configPath = configPath
        self.checkURL = Self.defaultCheckURL
    }

    /// Читает сохранённые настройки.
    public static func load(from store: any SettingsStore) -> Settings {
        var settings = Settings(
            binaryPath: nonEmpty(store.string(for: .binaryPath)),
            configPath: nonEmpty(store.string(for: .configPath))
        )
        // Сохранённое значение, не прошедшее проверку, заменяется адресом по умолчанию.
        if let stored = store.string(for: .checkURL) {
            settings.setCheckURL(stored)
        }
        return settings
    }

    /// Сохраняет настройки.
    public func save(to store: any SettingsStore) {
        store.set(Self.nonEmpty(binaryPath), for: .binaryPath)
        store.set(Self.nonEmpty(configPath), for: .configPath)
        store.set(checkURL.absoluteString, for: .checkURL)
    }

    /// Заменяет адрес проверки. Некорректный адрес отклоняется: возвращается
    /// `false`, прежнее значение остаётся (FR-044).
    @discardableResult
    public mutating func setCheckURL(_ text: String) -> Bool {
        guard let url = Self.validatedCheckURL(text) else { return false }
        checkURL = url
        return true
    }

    /// Возвращает адрес проверки по умолчанию (FR-043).
    public mutating func restoreDefaultCheckURL() {
        checkURL = Self.defaultCheckURL
    }

    /// Корректный адрес проверки: URL со схемой `https` и узлом, который можно
    /// подставить в запрос (R-20).
    public static func validatedCheckURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            !trimmed.isEmpty,
            !trimmed.contains(where: \.isWhitespace),
            let components = URLComponents(string: trimmed),
            components.scheme?.lowercased() == "https",
            let host = components.host, !host.isEmpty,
            let url = URL(string: trimmed),
            CheckParameters.requestHost(of: url) != nil,
            CheckParameters.requestPort(of: url) != nil
        else { return nil }
        return url
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
