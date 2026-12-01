import Synchronization
import WireproxyCore

/// Подставная отправка сигналов: сигналов не отправляет, вызовы записывает.
public final class FakeSignalSender: SignalSender {
    public struct Sent: Sendable, Equatable {
        public var signal: ProcessSignal
        public var token: ProcessToken
    }

    private struct State {
        var sent: [Sent] = []
        var outcomes: [ProcessSignal: SignalOutcome] = [:]
        var onSend: (@Sendable (Sent) -> Void)?
    }

    private let state = Mutex(State())

    public init() {}

    /// Итог для сигнала этого вида; без указания — `delivered`.
    public func setOutcome(_ outcome: SignalOutcome, for signal: ProcessSignal) {
        state.withLock { $0.outcomes[signal] = outcome }
    }

    /// Вызывается после записи каждого сигнала: тест может, например, завершить «процесс».
    public func onSend(_ handler: (@Sendable (Sent) -> Void)?) {
        state.withLock { $0.onSend = handler }
    }

    public var sent: [Sent] { state.withLock { $0.sent } }

    public func send(_ signal: ProcessSignal, to token: ProcessToken) -> SignalOutcome {
        let record = Sent(signal: signal, token: token)
        let (outcome, handler) = state.withLock { state -> (SignalOutcome, (@Sendable (Sent) -> Void)?) in
            state.sent.append(record)
            return (state.outcomes[signal] ?? .delivered, state.onSend)
        }
        if outcome == .delivered {
            handler?(record)
        }
        return outcome
    }
}
