import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Отмена ожидающего запуска и граница создания процесса (FR-066).
@Suite struct LaunchCancellationTests {
    struct CreationFailed: Error, Equatable {}

    static func eventually(_ timeout: Duration = .seconds(3), _ condition: @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return condition()
    }

    @Test func cancellationAcceptedBeforeTheBoundaryCreatesNothing() {
        let cancellation = LaunchCancellation()
        let created = Flag()
        cancellation.cancel()

        let result = cancellation.unlessCancelled { () -> Int in
            created.set()
            return 1
        }

        #expect(result == nil)
        #expect(!created.isSet)
        #expect(cancellation.isCancelled)
    }

    @Test func withoutACancellationTheProcessIsCreatedAndALaterCancellationIsStillAccepted() {
        let cancellation = LaunchCancellation()

        #expect(cancellation.unlessCancelled { 1 } == 1)
        #expect(!cancellation.isCancelled)

        cancellation.cancel()
        #expect(cancellation.isCancelled)
    }

    @Test func failureOfTheCreationIsPassedOn() {
        let cancellation = LaunchCancellation()
        #expect(throws: CreationFailed()) {
            _ = try cancellation.unlessCancelled { () throws(CreationFailed) -> Int in throw CreationFailed() }
        }
        #expect(!cancellation.isCancelled)
    }

    @Test func cancellationThatArrivesDuringTheCreationIsAcceptedOnlyAfterIt() async {
        // Создание процесса идёт: отмена ждёт его конца. Принятая отмена
        // застаёт либо отсутствие процесса навсегда, либо уже созданный процесс.
        let cancellation = LaunchCancellation()
        let creating = Pause()
        let created = Flag()
        let accepted = Flag()
        let createdWhenAccepted = Flag()
        creating.arm()
        DispatchQueue.global().async {
            _ = cancellation.unlessCancelled { () -> Int in
                creating.hit()
                created.set()
                return 1
            }
        }
        #expect(await Self.eventually { creating.isEntered })

        DispatchQueue.global().async {
            cancellation.cancel()
            if created.isSet { createdWhenAccepted.set() }
            accepted.set()
        }

        let acceptedDuringTheCreation = await Self.eventually(.milliseconds(300)) { accepted.isSet }
        #expect(!acceptedDuringTheCreation)
        creating.release()
        #expect(await Self.eventually { accepted.isSet })
        #expect(createdWhenAccepted.isSet)
        #expect(cancellation.isCancelled)
    }
}
