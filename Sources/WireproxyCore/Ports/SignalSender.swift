import Foundation

/// Сигналы, которые приложение отправляет управляемому процессу (R-06).
public enum ProcessSignal: Sendable, Equatable {
    /// Корректная остановка.
    case interrupt
    /// Принудительное завершение.
    case kill

    /// Номер сигнала в системе: `SIGINT` либо `SIGKILL`.
    public var number: Int32 {
        switch self {
        case .interrupt: SIGINT
        case .kill: SIGKILL
        }
    }
}

/// Итог отправки сигнала (R-08).
public enum SignalOutcome: Sendable, Equatable {
    case delivered
    /// Экземпляр с таким токеном уже завершился.
    case noSuchProcess
    case failed(systemErrorCode: Int32?)
}

/// Порт отправки сигналов. Сигнал адресуется только токеном экземпляра
/// процесса, а не PID (R-08).
public protocol SignalSender: Sendable {
    func send(_ signal: ProcessSignal, to token: ProcessToken) -> SignalOutcome
}
