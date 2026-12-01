import Foundation
import Synchronization
import WireproxyCore

/// Подставные часы: время идёт только по указанию теста.
public final class FakeClock: AppClock {
    private struct Scheduled {
        var id: UInt64
        var deadline: MonotonicInstant
        var handler: @Sendable () -> Void
    }

    private struct State {
        var now: MonotonicInstant
        var wall: Date
        var timers: [Scheduled] = []
        var nextID: UInt64 = 0
    }

    private final class Handle: ClockTimer {
        let id: UInt64
        let cancelAction: @Sendable (UInt64) -> Void

        init(id: UInt64, cancelAction: @escaping @Sendable (UInt64) -> Void) {
            self.id = id
            self.cancelAction = cancelAction
        }

        func cancel() {
            cancelAction(id)
        }
    }

    private let state: Mutex<State>

    public init(
        now: MonotonicInstant = MonotonicInstant(nanoseconds: 1_000_000_000_000),
        wallTime: Date = Date(timeIntervalSince1970: 1_800_000_000)
    ) {
        state = Mutex(State(now: now, wall: wallTime))
    }

    public func now() -> MonotonicInstant {
        state.withLock { $0.now }
    }

    public func wallTime() -> Date {
        state.withLock { $0.wall }
    }

    public func schedule(at deadline: MonotonicInstant, _ handler: @escaping @Sendable () -> Void) -> any ClockTimer {
        let id = state.withLock { state -> UInt64 in
            state.nextID += 1
            state.timers.append(Scheduled(id: state.nextID, deadline: deadline, handler: handler))
            return state.nextID
        }
        return Handle(id: id) { [weak self] id in
            self?.state.withLock { $0.timers.removeAll { $0.id == id } }
        }
    }

    /// Число запланированных и ещё не сработавших таймеров.
    public var pendingTimerCount: Int {
        state.withLock { $0.timers.count }
    }

    /// Сроки запланированных таймеров по возрастанию.
    public var pendingDeadlines: [MonotonicInstant] {
        state.withLock { $0.timers.map(\.deadline).sorted() }
    }

    /// Сдвигает время на `duration` и вызывает обработчики наступивших таймеров
    /// в порядке сроков; при равных сроках — в порядке планирования. Таймер,
    /// запланированный обработчиком в пределах сдвига, тоже срабатывает.
    public func advance(by duration: Duration) {
        let target = state.withLock { $0.now.advanced(by: duration) }
        while true {
            let next = state.withLock { state -> Scheduled? in
                let due = state.timers
                    .filter { $0.deadline <= target }
                    .min { ($0.deadline, $0.id) < ($1.deadline, $1.id) }
                guard let due else {
                    state.wall += Self.seconds(from: state.now, to: target)
                    state.now = target
                    return nil
                }
                state.timers.removeAll { $0.id == due.id }
                if due.deadline > state.now {
                    state.wall += Self.seconds(from: state.now, to: due.deadline)
                    state.now = due.deadline
                }
                return due
            }
            guard let next else { return }
            next.handler()
        }
    }

    private static func seconds(from start: MonotonicInstant, to end: MonotonicInstant) -> TimeInterval {
        Double(start.duration(to: end).wholeNanoseconds) / 1_000_000_000
    }
}
