import Synchronization
import Testing
import TestSupport
import WireproxyCore

/// Подставные часы — основа тестов расписания, поэтому их поведение проверяется отдельно.
@Suite struct FakeClockTests {
    @Test func timersFireInDeadlineOrderAndNotBeforeDeadline() {
        let clock = FakeClock()
        let fired = Mutex<[String]>([])
        _ = clock.schedule(after: .seconds(2)) { fired.withLock { $0.append("two") } }
        _ = clock.schedule(after: .seconds(1)) { fired.withLock { $0.append("one") } }

        clock.advance(by: .milliseconds(999))
        #expect(fired.withLock { $0 } == [])

        clock.advance(by: .milliseconds(1))
        #expect(fired.withLock { $0 } == ["one"])

        clock.advance(by: .seconds(5))
        #expect(fired.withLock { $0 } == ["one", "two"])
        #expect(clock.pendingTimerCount == 0)
    }

    @Test func cancelledTimerDoesNotFire() {
        let clock = FakeClock()
        let fired = Mutex(0)
        let timer = clock.schedule(after: .seconds(1)) { fired.withLock { $0 += 1 } }
        timer.cancel()

        clock.advance(by: .seconds(10))
        #expect(fired.withLock { $0 } == 0)
    }

    @Test func handlerSeesItsDeadlineAndMayScheduleWithinTheSameAdvance() {
        let clock = FakeClock()
        let start = clock.now()
        let wallStart = clock.wallTime()
        let seen = Mutex<[Duration]>([])
        _ = clock.schedule(after: .seconds(60)) {
            seen.withLock { $0.append(start.duration(to: clock.now())) }
            _ = clock.schedule(after: .seconds(60)) {
                seen.withLock { $0.append(start.duration(to: clock.now())) }
            }
        }

        clock.advance(by: .seconds(125))
        #expect(seen.withLock { $0 } == [.seconds(60), .seconds(120)])
        #expect(start.duration(to: clock.now()) == .seconds(125))
        #expect(clock.wallTime().timeIntervalSince(wallStart) == 125)
    }
}
