import Synchronization
import WireproxyCore

/// Подставной источник сведений о процессах. Ответы задаёт тест; для каждого
/// PID можно задать последовательность ответов — последний повторяется.
public final class FakeProcessInspector: ProcessInspector {
    private struct State {
        var tokens: [Int32: [Result<ProcessToken, ProcessLookupFailure>]] = [:]
        var traits: [Int32: [Result<ProcessTraits, ProcessLookupFailure>]] = [:]
        var defaultToken: Result<ProcessToken, ProcessLookupFailure> = .failure(.noSuchProcess)
        var candidates: Result<[Int32], ProcessLookupFailure> = .success([])
        var bootSession: String? = "TEST-BOOT-SESSION"
        var tokenCalls: [Int32] = []
        var traitsCalls: [Int32] = []
        var candidateCalls: [String] = []
    }

    private let state = Mutex(State())

    public init() {}

    public func setTokens(_ results: [Result<ProcessToken, ProcessLookupFailure>], forPID pid: Int32) {
        state.withLock { $0.tokens[pid] = results }
    }

    public func setTraits(_ results: [Result<ProcessTraits, ProcessLookupFailure>], forPID pid: Int32) {
        state.withLock { $0.traits[pid] = results }
    }

    /// Ответ о токене для PID, которому ответы не заданы.
    public func setDefaultToken(_ result: Result<ProcessToken, ProcessLookupFailure>) {
        state.withLock { $0.defaultToken = result }
    }

    public func setCandidates(_ result: Result<[Int32], ProcessLookupFailure>) {
        state.withLock { $0.candidates = result }
    }

    public func setBootSessionUUID(_ value: String?) {
        state.withLock { $0.bootSession = value }
    }

    public var tokenCalls: [Int32] { state.withLock { $0.tokenCalls } }
    public var traitsCalls: [Int32] { state.withLock { $0.traitsCalls } }
    public var candidateCalls: [String] { state.withLock { $0.candidateCalls } }

    public func token(forPID pid: Int32) -> Result<ProcessToken, ProcessLookupFailure> {
        state.withLock { state in
            state.tokenCalls.append(pid)
            return Self.next(&state.tokens[pid]) ?? state.defaultToken
        }
    }

    public func traits(forPID pid: Int32) -> Result<ProcessTraits, ProcessLookupFailure> {
        state.withLock { state in
            state.traitsCalls.append(pid)
            return Self.next(&state.traits[pid]) ?? .failure(.noSuchProcess)
        }
    }

    public func processIDs(executablePath: String) -> Result<[Int32], ProcessLookupFailure> {
        state.withLock { state in
            state.candidateCalls.append(executablePath)
            return state.candidates
        }
    }

    public func bootSessionUUID() -> String? {
        state.withLock { $0.bootSession }
    }

    private static func next<T>(_ queue: inout [T]?) -> T? {
        guard var items = queue, let first = items.first else { return nil }
        if items.count > 1 {
            items.removeFirst()
            queue = items
        }
        return first
    }
}

/// Подставной источник показателей процесса.
public final class FakeMetricsReader: MetricsReader {
    private struct State {
        var usage: [Int32: ProcessUsage] = [:]
        var calls: [Int32] = []
    }

    private let state = Mutex(State())

    public init() {}

    public func setUsage(_ usage: ProcessUsage?, forPID pid: Int32) {
        state.withLock { $0.usage[pid] = usage }
    }

    public var calls: [Int32] { state.withLock { $0.calls } }

    public func usage(ofPID pid: Int32) -> ProcessUsage? {
        state.withLock { state in
            state.calls.append(pid)
            return state.usage[pid]
        }
    }
}

/// Подставное событие завершения процесса: подписки записываются, событие подаёт тест.
public final class FakeProcessExitWatcher: ProcessExitWatcher {
    private final class Subscription: ProcessExitSubscription {
        let pid: Int32
        let onExit: @Sendable () -> Void
        let cancelled = Mutex(false)

        init(pid: Int32, onExit: @escaping @Sendable () -> Void) {
            self.pid = pid
            self.onExit = onExit
        }

        func cancel() {
            cancelled.withLock { $0 = true }
        }
    }

    private let subscriptions = Mutex<[Subscription]>([])

    public init() {}

    /// PID всех подписок в порядке создания, включая снятые.
    public var watched: [Int32] { subscriptions.withLock { $0.map(\.pid) } }
    /// PID действующих подписок.
    public var active: [Int32] {
        subscriptions.withLock { $0.filter { !$0.cancelled.withLock { $0 } }.map(\.pid) }
    }

    public func watch(pid: Int32, onExit: @escaping @Sendable () -> Void) -> any ProcessExitSubscription {
        let subscription = Subscription(pid: pid, onExit: onExit)
        subscriptions.withLock { $0.append(subscription) }
        return subscription
    }

    /// Процесс завершился: событие получают действующие подписки на этот PID.
    public func fire(pid: Int32) {
        let targets = subscriptions.withLock { $0.filter { $0.pid == pid && !$0.cancelled.withLock { $0 } } }
        for target in targets { target.onExit() }
    }
}
