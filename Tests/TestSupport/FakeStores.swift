import Foundation
import Synchronization
import WireproxyCore

/// Подставное хранилище настроек в памяти.
public final class FakeSettingsStore: SettingsStore {
    private let values = Mutex<[SettingsKey: String]>([:])

    public init(_ initial: [SettingsKey: String] = [:]) {
        values.withLock { $0 = initial }
    }

    public var snapshot: [SettingsKey: String] { values.withLock { $0 } }

    public func string(for key: SettingsKey) -> String? {
        values.withLock { $0[key] }
    }

    public func set(_ value: String?, for key: SettingsKey) {
        values.withLock { $0[key] = value }
    }
}

/// Подставное хранилище записи экземпляра. Исход чтения и отказы задаёт тест.
public final class FakeInstanceRecordStore: InstanceRecordStore {
    public enum Operation: Sendable, Equatable {
        case read
        case save(InstanceRecord)
        case remove
    }

    private struct State {
        var content: InstanceRecordReadResult = .absent
        var saveFailure: InstanceRecordStoreFailure?
        var removeFailure: InstanceRecordStoreFailure?
        var operations: [Operation] = []
        var onSave: (@Sendable (InstanceRecord) -> Void)?
    }

    private let state = Mutex(State())

    public init() {}

    /// Вызывается после каждого успешного сохранения: тест может приостановить
    /// его либо подать событие в этот момент.
    public func onSave(_ handler: (@Sendable (InstanceRecord) -> Void)?) {
        state.withLock { $0.onSave = handler }
    }

    public func setContent(_ content: InstanceRecordReadResult) {
        state.withLock { $0.content = content }
    }

    public func failSaves(with failure: InstanceRecordStoreFailure?) {
        state.withLock { $0.saveFailure = failure }
    }

    public func failRemovals(with failure: InstanceRecordStoreFailure?) {
        state.withLock { $0.removeFailure = failure }
    }

    public var content: InstanceRecordReadResult { state.withLock { $0.content } }
    public var operations: [Operation] { state.withLock { $0.operations } }

    public func read() -> InstanceRecordReadResult {
        state.withLock { state in
            state.operations.append(.read)
            return state.content
        }
    }

    public func save(_ record: InstanceRecord) throws(InstanceRecordStoreFailure) {
        let failure = state.withLock { state -> InstanceRecordStoreFailure? in
            state.operations.append(.save(record))
            if state.saveFailure == nil {
                state.content = .record(record)
            }
            return state.saveFailure
        }
        if let failure { throw failure }
        state.withLock { $0.onSave }?(record)
    }

    public func remove() throws(InstanceRecordStoreFailure) {
        let failure = state.withLock { state -> InstanceRecordStoreFailure? in
            state.operations.append(.remove)
            if state.removeFailure == nil {
                state.content = .absent
            }
            return state.removeFailure
        }
        if let failure { throw failure }
    }
}

/// Подставная блокировка единственного экземпляра.
public final class FakeInstanceLock: InstanceLock {
    private struct State {
        var outcome: InstanceLockOutcome
        var attempts = 0
    }

    private let state: Mutex<State>

    public init(outcome: InstanceLockOutcome = .acquired) {
        state = Mutex(State(outcome: outcome))
    }

    public var attempts: Int { state.withLock { $0.attempts } }

    public func acquire() -> InstanceLockOutcome {
        state.withLock { state in
            state.attempts += 1
            return state.outcome
        }
    }
}

/// Подставное хранилище логов в памяти.
public final class FakeLogStore: LogStore {
    private let records = Mutex<[StoredLogRecord]>([])
    /// Задержанная запись сообщений приложения: так тест воспроизводит медленный диск.
    private let held = Mutex<DispatchSemaphore?>(nil)

    public init() {}

    public var allRecords: [StoredLogRecord] { records.withLock { $0 } }

    /// Запись сообщений приложения ждёт, пока тест не вызовет `releaseMessages`.
    public func holdMessages() { held.withLock { $0 = DispatchSemaphore(value: 0) } }

    public func releaseMessages() {
        let gate = held.withLock { gate -> DispatchSemaphore? in
            defer { gate = nil }
            return gate
        }
        gate?.signal()
    }

    public func appendOutputLine(_ line: Data, receivedAt: Date) {
        records.withLock { $0.append(StoredLogRecord(timestamp: receivedAt, source: .wireproxy, text: line)) }
    }

    public func appendMessage(_ message: DiagnosticMessage, createdAt: Date) {
        if let gate = held.withLock({ $0 }) {
            gate.wait()
            gate.signal()
        }
        let text = Data(MessageCatalogue.text(for: message).utf8)
        records.withLock { $0.append(StoredLogRecord(timestamp: createdAt, source: .manager, text: text)) }
    }

    public func latestRecords(limit: Int) -> [StoredLogRecord] {
        records.withLock { Array($0.suffix(max(0, limit))) }
    }
}

/// Подставной потребитель вывода: собирает датаграммы.
public final class FakeOutputConsumer: OutputConsumer {
    private struct State {
        var datagrams: [[UInt8]] = []
        var ended = false
    }

    private let state = Mutex(State())

    public init() {}

    public var datagrams: [[UInt8]] { state.withLock { $0.datagrams } }
    public var ended: Bool { state.withLock { $0.ended } }

    public func consume(datagram: UnsafeRawBufferPointer) {
        let bytes = [UInt8](datagram)
        state.withLock { $0.datagrams.append(bytes) }
    }

    public func outputEnded() {
        state.withLock { $0.ended = true }
    }
}
