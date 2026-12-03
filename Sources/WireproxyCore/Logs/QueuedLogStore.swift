import Foundation
import Synchronization

/// Запись сообщений приложения в лог вне обработки команд (R-14; FR-068,
/// SC-002, SC-004, SC-013). Супервизор, последовательность запуска и
/// планировщик проверок передают сообщение и сразу продолжают работу: запись
/// в файл идёт в одной последовательной очереди, в порядке передачи. Очередь
/// ограничена `pendingLimit` сообщениями; сообщение сверх предела теряется
/// (FR-033: о потерях приложение не узнаёт). Повторных попыток нет.
///
/// Вывод процесса через очередь не идёт: его пишет конвейер на потоке
/// читателя вывода, вне обработки команд. Чтение логов — напрямую.
public final class QueuedLogStore: LogStore, Sendable {
    /// Ожидающих записи сообщений не больше: при работающем диске очередь пуста.
    public static let pendingLimit = 64

    private let store: any LogStore
    private let queue = DispatchQueue(label: "local.wireproxy-manager.log-messages")
    /// Сообщения, переданные и ещё не записанные: длина очереди, не счётчик событий.
    private let pending = Mutex(0)

    public init(_ store: any LogStore) {
        self.store = store
    }

    public func appendOutputLine(_ line: Data, receivedAt: Date) {
        store.appendOutputLine(line, receivedAt: receivedAt)
    }

    public func appendMessage(_ message: DiagnosticMessage, createdAt: Date) {
        let accepted = pending.withLock { count -> Bool in
            guard count < Self.pendingLimit else { return false }
            count += 1
            return true
        }
        guard accepted else { return }
        queue.async { [self] in
            store.appendMessage(message, createdAt: createdAt)
            pending.withLock { $0 -= 1 }
        }
    }

    public func latestRecords(limit: Int) -> [StoredLogRecord] {
        store.latestRecords(limit: limit)
    }
}

extension QueuedLogStore: StoredStateReporting {
    /// Длина очереди (R-19): не больше `pendingLimit`.
    public var storedState: [(name: String, value: Any)] {
        [("pending", pending.withLock { $0 })]
    }
}
