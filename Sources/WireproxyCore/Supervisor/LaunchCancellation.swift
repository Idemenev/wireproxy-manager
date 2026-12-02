import Synchronization

/// Отмена ожидающего запуска выходом из приложения (FR-066) и граница
/// создания процесса.
///
/// Принятие отмены и решение о создании процесса идут по очереди, под одной
/// блокировкой. Поэтому принятая отмена застаёт одно из двух: процесс не
/// создан и уже не будет создан — либо он создан, и тогда действуют правила
/// остановки при выходе. Промежутка «отмена принята, а процесс всё же
/// создаётся» нет.
public final class LaunchCancellation: Sendable {
    private let cancelled = Mutex(false)

    public init() {}

    public var isCancelled: Bool { cancelled.withLock { $0 } }

    /// Принимает отмену. Если процесс в эту минуту создаётся, вызов ждёт
    /// конца его создания.
    public func cancel() {
        cancelled.withLock { $0 = true }
    }

    /// Граница запуска: создаёт процесс, если отмена не принята; иначе `nil`.
    /// Блокировка удерживается на время создания; `create` к этому объекту
    /// не обращается.
    public func unlessCancelled<Value: Sendable, Failure: Error>(
        _ create: () throws(Failure) -> Value
    ) throws(Failure) -> Value? {
        try cancelled.withLock { cancelled throws(Failure) -> Value? in
            if cancelled { return nil }
            return try create()
        }
    }
}

extension LaunchCancellation: StoredStateReporting {
    public var storedState: [(name: String, value: Any)] { [("cancelled", isCancelled)] }
}
