import Foundation

/// Управляемый процесс (data-model.md `ManagedProcess`). Только в памяти.
public struct ManagedProcess: Sendable, Equatable {
    public enum Origin: Sendable, Equatable {
        /// Запущен в этом сеансе приложения.
        case launched
        /// Взят под управление после сбоя приложения.
        case adopted
    }

    public enum Output: Sendable, Equatable {
        case receiving
        /// Вывод восстановленного процесса приложению недоступен (FR-070).
        case unavailableUntilRestart
    }

    /// Запись экземпляра: по ней подтверждается принадлежность.
    public var identity: InstanceRecord
    /// Единственный способ адресовать сигнал (R-08); пусто, пока принадлежность не подтверждена.
    public var token: ProcessToken?
    public var origin: Origin
    /// Время старта процесса: от него считается время работы (FR-030).
    public var startedAt: Date
    /// Фактические адреса рабочей конфигурации (FR-067).
    public var listeners: [InstanceRecord.Listener]
    public var proxies: [ProxyEndpoint]
    public var output: Output

    public init(
        identity: InstanceRecord, token: ProcessToken?, origin: Origin, startedAt: Date,
        listeners: [InstanceRecord.Listener], proxies: [ProxyEndpoint], output: Output
    ) {
        self.identity = identity
        self.token = token
        self.origin = origin
        self.startedAt = startedAt
        self.listeners = listeners
        self.proxies = proxies
        self.output = output
    }
}
