import Foundation
import Synchronization
import Testing
import WireproxyCore
import WireproxySystem

/// Системные часы (R-12): монотонное время и таймеры без допуска на опоздание.
@Suite struct SystemClockTests {
    /// Ждёт срабатывания обработчика не дольше `timeout`.
    static func wait(timeout: Duration, for read: () -> MonotonicInstant?) async -> MonotonicInstant? {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if let fired = read() { return fired }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return read()
    }

    @Test func timeMovesForwardAndWallTimeIsTheSystemTime() async throws {
        let clock = SystemClock()
        let first = clock.now()
        try await Task.sleep(for: .milliseconds(20))
        let second = clock.now()

        #expect(first.duration(to: second) >= .milliseconds(20))
        #expect(first.duration(to: second) < .seconds(5))
        #expect(abs(clock.wallTime().timeIntervalSinceNow) < 1)
    }

    @Test func timerFiresOnceAtItsDeadline() async {
        let clock = SystemClock()
        let fired = Mutex<MonotonicInstant?>(nil)
        let count = Mutex(0)
        let start = clock.now()

        _ = clock.schedule(after: .milliseconds(150)) {
            count.withLock { $0 += 1 }
            fired.withLock { $0 = clock.now() }
        }

        let moment = await Self.wait(timeout: .seconds(3)) { fired.withLock { $0 } }
        let elapsed = moment.map { start.duration(to: $0) }
        #expect(elapsed != nil)
        if let elapsed {
            #expect(elapsed >= .milliseconds(150))
            #expect(elapsed < .milliseconds(250))
        }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(count.withLock { $0 } == 1)
    }

    @Test func timerWithPastDeadlineFiresAtOnce() async {
        let clock = SystemClock()
        let fired = Mutex<MonotonicInstant?>(nil)

        _ = clock.schedule(at: clock.now().advanced(by: .seconds(-5))) {
            fired.withLock { $0 = clock.now() }
        }

        let moment = await Self.wait(timeout: .seconds(1)) { fired.withLock { $0 } }
        #expect(moment != nil)
    }

    @Test func cancelledTimerDoesNotFire() async {
        let clock = SystemClock()
        let fired = Mutex<MonotonicInstant?>(nil)

        let timer = clock.schedule(after: .milliseconds(100)) {
            fired.withLock { $0 = clock.now() }
        }
        timer.cancel()

        let moment = await Self.wait(timeout: .milliseconds(400)) { fired.withLock { $0 } }
        #expect(moment == nil)
    }
}
