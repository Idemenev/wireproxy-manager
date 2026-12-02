import Foundation
import Synchronization
import WireproxyCore

/// Событие ядра о завершении процесса, который не является дочерним:
/// восстановленный процесс (R-08). Подписка начинается при создании объекта,
/// поэтому её можно создать до подтверждения принадлежности. Код завершения
/// такого процесса недоступен.
public final class ProcessExitMonitor: ProcessExitSubscription {
    private let source: any DispatchSourceProcess
    private let onExit: @Sendable () -> Void
    /// Событие доставлено либо подписка снята.
    private let finished = Mutex(false)

    /// Источник сведений о процессе передаётся параметром, чтобы тесты могли
    /// проверить поведение при отказе системы.
    public init(
        pid: Int32,
        lookup: (Int32) -> ProcessLookupFailure? = { SystemProcessInspector.lookupFailure(forPID: $0) },
        onExit: @escaping @Sendable () -> Void
    ) {
        let queue = DispatchQueue(label: "local.wireproxy-manager.process-exit")
        self.onExit = onExit
        source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        source.setEventHandler { [weak self] in self?.deliver() }
        source.resume()
        // Процесс мог завершиться до подписки: тогда событие ядра не придёт.
        // Завершение подтверждает только ответ системы «процесса нет». Отказ
        // дать сведения и чужой процесс под этим PID его не подтверждают:
        // решение остаётся за проверкой принадлежности.
        if lookup(pid) == .noSuchProcess {
            queue.async { [weak self] in self?.deliver() }
        }
    }

    deinit {
        source.cancel()
    }

    /// Снимает подписку; после этого событие не приходит.
    public func cancel() {
        finished.withLock { $0 = true }
        source.cancel()
    }

    private func deliver() {
        let first = finished.withLock { done -> Bool in
            defer { done = true }
            return !done
        }
        guard first else { return }
        source.cancel()
        onExit()
    }
}

extension ProcessExitMonitor: StoredStateReporting {
    /// Доставлено ли событие либо снята ли подписка (R-19): одно значение.
    public var storedState: [(name: String, value: Any)] {
        [("finished", finished.withLock { $0 })]
    }
}

/// Событие завершения процесса средствами ядра (R-08).
public struct SystemProcessExitWatcher: ProcessExitWatcher {
    public init() {}

    public func watch(pid: Int32, onExit: @escaping @Sendable () -> Void) -> any ProcessExitSubscription {
        ProcessExitMonitor(pid: pid, onExit: onExit)
    }
}
