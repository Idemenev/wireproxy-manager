import Foundation

/// Состояние соединения одного прокси (data-model.md `ConnectivityState`, FR-023).
public enum ConnectivityState: Sendable, Hashable {
    /// Процесс не запущен.
    case notChecked
    /// Процесс запущен, прокси проверяемый, актуального результата нет.
    case checking
    case available(at: Date)
    case unavailable(reason: CheckFailureReason, at: Date)
    /// Процесс взят под управление, а учётные данные прокси получить не удалось (FR-073, R-08).
    case checkUnavailable

    /// Надпись состояния в меню (contracts/ui.md).
    public var label: String {
        switch self {
        case .notChecked: "Not checked"
        case .checking: "Checking…"
        case .available: "Available"
        case .unavailable: "Unavailable"
        case .checkUnavailable: "Check unavailable"
        }
    }

    /// Проверяемый прокси: любой, кроме `checkUnavailable` (FR-073).
    public var isCheckable: Bool { self != .checkUnavailable }
}
