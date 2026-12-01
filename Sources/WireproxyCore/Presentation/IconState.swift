/// Состояние значка в строке меню (data-model.md `IconState`, FR-003).
public enum IconState: Sendable, Hashable, CaseIterable {
    case stopped
    case failed
    case unavailable
    case checking
    case checkUnavailable
    case available

    /// Вычисляет значок из состояния процесса и состояний соединения. При
    /// работающем процессе берётся первое выполненное условие по порядку:
    /// `unavailable`, `checking`, `checkUnavailable`, `available`.
    public init(process: ProcessState, proxies: [ConnectivityState]) {
        switch process {
        case .stopped, .starting, .stopping:
            self = .stopped
        case .failed:
            self = .failed
        case .running:
            let isUnavailable = proxies.contains { if case .unavailable = $0 { true } else { false } }
            let isAvailable = !proxies.isEmpty && proxies.allSatisfy { if case .available = $0 { true } else { false } }
            if isUnavailable {
                self = .unavailable
            } else if proxies.contains(.checking) {
                self = .checking
            } else if proxies.contains(.checkUnavailable) {
                // Сам по себе значок `unavailable` не даёт: неуспешной проверки не было.
                self = .checkUnavailable
            } else if isAvailable {
                self = .available
            } else {
                // Результата проверки ещё нет.
                self = .checking
            }
        }
    }
}
