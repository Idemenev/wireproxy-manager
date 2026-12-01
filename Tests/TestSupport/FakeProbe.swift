import Synchronization
import WireproxyCore

/// Подставная проба соединения: запрос не отправляется; вызов ждёт, пока тест
/// не завершит его методом `complete`.
public final class FakeConnectivityProbe: ConnectivityProbe {
    private struct Pending {
        var id: Int
        var request: ProbeRequest
        var continuation: CheckedContinuation<ProbeOutcome, Never>?
    }

    private struct State {
        var nextID = 0
        var requests: [ProbeRequest] = []
        var pending: [Pending] = []
        var cancelled: [ProbeRequest] = []
    }

    private let state = Mutex(State())

    public init() {}

    /// Все запросы в порядке вызова, включая завершённые.
    public var requests: [ProbeRequest] { state.withLock { $0.requests } }

    /// Запросы, которые ещё не завершены.
    public var pendingRequests: [ProbeRequest] { state.withLock { $0.pending.map(\.request) } }

    /// Запросы, отменённые вызывающей стороной.
    public var cancelledRequests: [ProbeRequest] { state.withLock { $0.cancelled } }

    public func check(_ request: ProbeRequest) async -> ProbeOutcome {
        let id = state.withLock { state -> Int in
            state.nextID += 1
            state.requests.append(request)
            state.pending.append(Pending(id: state.nextID, request: request, continuation: nil))
            return state.nextID
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let alreadyGone = state.withLock { state -> Bool in
                    guard let index = state.pending.firstIndex(where: { $0.id == id }) else { return true }
                    state.pending[index].continuation = continuation
                    return false
                }
                if alreadyGone {
                    continuation.resume(returning: .failure(reason: .connectionFailed, systemErrorCode: nil))
                }
            }
        } onCancel: {
            let continuation = state.withLock { state -> CheckedContinuation<ProbeOutcome, Never>? in
                guard let index = state.pending.firstIndex(where: { $0.id == id }) else { return nil }
                let entry = state.pending.remove(at: index)
                state.cancelled.append(entry.request)
                return entry.continuation
            }
            continuation?.resume(returning: .failure(reason: .connectionFailed, systemErrorCode: nil))
        }
    }

    /// Завершает самый ранний незавершённый запрос к этому прокси. Возвращает
    /// `false`, если такого запроса нет.
    @discardableResult
    public func complete(proxyPort: UInt16, with outcome: ProbeOutcome) -> Bool {
        let continuation = state.withLock { state -> CheckedContinuation<ProbeOutcome, Never>? in
            guard let index = state.pending.firstIndex(where: {
                $0.request.proxyPort == proxyPort && $0.continuation != nil
            }) else { return nil }
            return state.pending.remove(at: index).continuation
        }
        continuation?.resume(returning: outcome)
        return continuation != nil
    }

    /// Ждёт, пока незавершённых запросов не станет `count`.
    public func waitForPending(count: Int) async {
        while state.withLock({ $0.pending.filter { $0.continuation != nil }.count }) != count {
            await Task.yield()
        }
    }
}

/// Подставная проверка занятости адресов.
public final class FakeAddressProbe: AddressProbe {
    private struct State {
        var occupied: Set<ListenAddress> = []
        var calls: [[ListenAddress]] = []
    }

    private let state = Mutex(State())

    public init() {}

    public func setOccupied(_ addresses: Set<ListenAddress>) {
        state.withLock { $0.occupied = addresses }
    }

    public var calls: [[ListenAddress]] { state.withLock { $0.calls } }

    public func occupied(among addresses: [ListenAddress]) -> [ListenAddress] {
        state.withLock { state in
            state.calls.append(addresses)
            return addresses.filter { state.occupied.contains($0) }
        }
    }
}

/// Подставная предварительная проверка: процесс не запускается, запросы записываются.
public final class FakePreflightRunner: PreflightRunner {
    private struct State {
        var results: [PreflightResult] = [.accepted]
        var requests: [PreflightRequest] = []
    }

    private let state = Mutex(State())

    public init() {}

    /// Последовательность итогов; последний повторяется.
    public func setResults(_ results: [PreflightResult]) {
        state.withLock { $0.results = results }
    }

    public var requests: [PreflightRequest] { state.withLock { $0.requests } }

    public func run(_ request: PreflightRequest) -> PreflightResult {
        state.withLock { state in
            state.requests.append(request)
            let result = state.results.first ?? .accepted
            if state.results.count > 1 { state.results.removeFirst() }
            return result
        }
    }
}
