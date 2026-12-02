/// Подписка на завершение процесса.
public protocol ProcessExitSubscription: Sendable {
    /// Снимает подписку; после этого событие не приходит.
    func cancel()
}

/// Порт события завершения процесса, который не является дочерним:
/// восстановленный процесс (R-08). Подписка начинается сразу, поэтому её можно
/// создать до подтверждения принадлежности. Событие приходит один раз; код
/// завершения такого процесса недоступен.
public protocol ProcessExitWatcher: Sendable {
    func watch(pid: Int32, onExit: @escaping @Sendable () -> Void) -> any ProcessExitSubscription
}
