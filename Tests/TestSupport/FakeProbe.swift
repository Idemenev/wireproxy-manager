import Foundation
import Synchronization
import WireproxyCore

/// Подставная проба соединения: запрос не отправляется; вызов ждёт, пока тест
/// не завершит его методом `complete`. «Соединение» начинается через допуск,
/// как у настоящей пробы: запрос, не получивший допуска, не начат и в
/// `requests` не попадает.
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
        var refused: [ProbeRequest] = []
        var answered = 0
        var beforeStart: (@Sendable (ProbeRequest) -> Void)?
        var onCancel: (@Sendable (ProbeRequest) -> Void)?
    }

    private let state = Mutex(State())

    public init() {}

    /// Все запросы в порядке вызова, включая завершённые.
    public var requests: [ProbeRequest] { state.withLock { $0.requests } }

    /// Запросы, которые ещё не завершены.
    public var pendingRequests: [ProbeRequest] { state.withLock { $0.pending.map(\.request) } }

    /// Сколько незавершённых запросов уже ждут ответа: их можно завершить методом `complete`.
    public var answerableCount: Int { state.withLock { $0.pending.filter { $0.continuation != nil }.count } }

    /// Запросы, отменённые вызывающей стороной.
    public var cancelledRequests: [ProbeRequest] { state.withLock { $0.cancelled } }

    /// Запросы, не получившие допуска: соединение не начато.
    public var refusedRequests: [ProbeRequest] { state.withLock { $0.refused } }

    /// Сколько вызовов проверки получили итог: каждый из них вернётся планировщику ответом.
    public var answeredCount: Int { state.withLock { $0.answered } }

    /// Вызывается в задаче запроса перед запросом допуска: тест удерживает в нём запрос до нужного момента.
    public func beforeStart(_ handler: (@Sendable (ProbeRequest) -> Void)?) {
        state.withLock { $0.beforeStart = handler }
    }

    /// Вызывается в обработчике отмены запроса, до его завершения.
    public func onCancel(_ handler: (@Sendable (ProbeRequest) -> Void)?) {
        state.withLock { $0.onCancel = handler }
    }

    public func check(_ request: ProbeRequest, permit: CheckPermit) async -> ProbeOutcome {
        state.withLock { $0.beforeStart }?(request)
        var admitted = 0
        let isAdmitted = permit.admit { _ in
            admitted = state.withLock { state -> Int in
                state.nextID += 1
                state.requests.append(request)
                state.pending.append(Pending(id: state.nextID, request: request, continuation: nil))
                return state.nextID
            }
        }
        guard isAdmitted else {
            state.withLock {
                $0.refused.append(request)
                $0.answered += 1
            }
            return .failure(reason: .connectionFailed, systemErrorCode: nil)
        }
        let id = admitted
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let alreadyGone = state.withLock { state -> Bool in
                    guard let index = state.pending.firstIndex(where: { $0.id == id }) else { return true }
                    state.pending[index].continuation = continuation
                    return false
                }
                if alreadyGone {
                    state.withLock { $0.answered += 1 }
                    continuation.resume(returning: .failure(reason: .connectionFailed, systemErrorCode: nil))
                }
            }
        } onCancel: {
            state.withLock { $0.onCancel }?(request)
            let continuation = state.withLock { state -> CheckedContinuation<ProbeOutcome, Never>? in
                guard let index = state.pending.firstIndex(where: { $0.id == id }) else { return nil }
                let entry = state.pending.remove(at: index)
                state.cancelled.append(entry.request)
                if entry.continuation != nil { state.answered += 1 }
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
            state.answered += 1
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
        var holds = false
        var cancellations = 0
        var waiting: DispatchSemaphore?
        var cancelled = false
        var onRun: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    public init() {}

    /// Последовательность итогов; последний повторяется.
    public func setResults(_ results: [PreflightResult]) {
        state.withLock { $0.results = results }
    }

    /// Вызывается в начале каждой проверки: тест может подать событие, пока она идёт.
    public func onRun(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.onRun = handler }
    }

    /// Проверка «идёт», пока тест не вызовет `resume` либо приложение — `cancel`.
    public func hold() {
        state.withLock { $0.holds = true }
    }

    /// Завершает удерживаемую проверку её обычным итогом.
    public func resume() {
        let waiting = state.withLock { state -> DispatchSemaphore? in
            state.holds = false
            return state.waiting
        }
        waiting?.signal()
    }

    public var requests: [PreflightRequest] { state.withLock { $0.requests } }
    public var cancellations: Int { state.withLock { $0.cancellations } }
    /// Проверка начата и удерживается.
    public var isRunning: Bool { state.withLock { $0.waiting != nil } }

    public func run(_ request: PreflightRequest, isCancelled: @Sendable () -> Bool) -> PreflightResult {
        state.withLock { $0.onRun }?()
        let waiting = state.withLock { state -> DispatchSemaphore? in
            state.requests.append(request)
            state.cancelled = false
            guard state.holds else { return nil }
            let semaphore = DispatchSemaphore(value: 0)
            state.waiting = semaphore
            return semaphore
        }
        waiting?.wait()
        return state.withLock { state in
            state.waiting = nil
            // Завершённый по отмене процесс проверки — завершение по сигналу.
            if state.cancelled { return .rejected(.signal(9)) }
            let result = state.results.first ?? .accepted
            if state.results.count > 1 { state.results.removeFirst() }
            return result
        }
    }

    public func cancel() {
        let waiting = state.withLock { state -> DispatchSemaphore? in
            state.cancellations += 1
            guard let waiting = state.waiting else { return nil }
            state.cancelled = true
            state.holds = false
            return waiting
        }
        waiting?.signal()
    }
}
