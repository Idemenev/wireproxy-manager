import Foundation
import WireproxyCore

/// Системная реализация порта часов (R-12, R-23).
///
/// Монотонное время — время работы системы; таймеры идут по той же шкале и
/// создаются без допуска на опоздание. Обработчики вызываются в очереди часов:
/// получатель сам переходит в свой контекст.
public final class SystemClock: AppClock {
    private let queue = DispatchQueue(label: "local.wireproxy-manager.clock")

    public init() {}

    public func now() -> MonotonicInstant {
        MonotonicInstant(nanoseconds: DispatchTime.now().uptimeNanoseconds)
    }

    /// Момент шкалы порта часов как срок очереди GCD: шкала одна — время
    /// работы системы. Так проба ждёт тот же срок, что задал планировщик (FR-026).
    public static func dispatchTime(_ instant: MonotonicInstant) -> DispatchTime {
        DispatchTime(uptimeNanoseconds: max(instant.nanoseconds, 1))
    }

    public func wallTime() -> Date {
        Date()
    }

    public func schedule(at deadline: MonotonicInstant, _ handler: @escaping @Sendable () -> Void) -> any ClockTimer {
        let source = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        let timer = SystemTimer(source: source)
        source.schedule(
            deadline: Self.dispatchTime(deadline),
            repeating: .never,
            leeway: .nanoseconds(0)
        )
        // Обработчик удерживает таймер до срабатывания или отмены; отмена освобождает обработчик.
        source.setEventHandler {
            handler()
            timer.cancel()
        }
        source.resume()
        return timer
    }
}

private final class SystemTimer: ClockTimer, @unchecked Sendable {
    // Источник событий потокобезопасен; другого состояния у таймера нет.
    private let source: any DispatchSourceTimer

    init(source: any DispatchSourceTimer) {
        self.source = source
    }

    func cancel() {
        source.cancel()
    }
}
