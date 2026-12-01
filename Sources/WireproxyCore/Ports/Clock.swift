import Foundation

/// Момент на монотонной шкале времени. Начало отсчёта произвольное.
public struct MonotonicInstant: Sendable, Hashable, Comparable {
    public var nanoseconds: UInt64

    public init(nanoseconds: UInt64) {
        self.nanoseconds = nanoseconds
    }

    public static func < (lhs: MonotonicInstant, rhs: MonotonicInstant) -> Bool {
        lhs.nanoseconds < rhs.nanoseconds
    }

    /// Момент, отстоящий на `duration`. Отрицательная длительность не уводит раньше начала отсчёта.
    public func advanced(by duration: Duration) -> MonotonicInstant {
        let delta = duration.wholeNanoseconds
        if delta >= 0 {
            return MonotonicInstant(nanoseconds: nanoseconds &+ UInt64(delta))
        }
        let back = UInt64(-delta)
        return MonotonicInstant(nanoseconds: nanoseconds > back ? nanoseconds - back : 0)
    }

    /// Длительность от этого момента до `other`; отрицательная, если `other` раньше.
    public func duration(to other: MonotonicInstant) -> Duration {
        if other.nanoseconds >= nanoseconds {
            return .nanoseconds(Int64(other.nanoseconds - nanoseconds))
        }
        return .nanoseconds(-Int64(nanoseconds - other.nanoseconds))
    }
}

extension Duration {
    /// Длительность в целых наносекундах.
    public var wholeNanoseconds: Int64 {
        let parts = components
        return parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000
    }
}

/// Запланированный таймер. Отмена после срабатывания ничего не делает.
public protocol ClockTimer: Sendable {
    func cancel()
}

/// Порт часов (R-23). Логика получает время и таймеры только через него,
/// поэтому правила расписания проверяются на подставных часах (R-12).
public protocol AppClock: Sendable {
    /// Текущий момент на монотонной шкале.
    func now() -> MonotonicInstant

    /// Текущее календарное время: время проверки, время записи лога.
    func wallTime() -> Date

    /// Одноразовый таймер без допуска на опоздание (R-12). Обработчик вызывается
    /// один раз, если таймер не отменён; поток вызова выбирает реализация.
    func schedule(at deadline: MonotonicInstant, _ handler: @escaping @Sendable () -> Void) -> any ClockTimer
}

extension AppClock {
    /// Одноразовый таймер через `delay` от текущего момента.
    public func schedule(after delay: Duration, _ handler: @escaping @Sendable () -> Void) -> any ClockTimer {
        schedule(at: now().advanced(by: delay), handler)
    }
}
