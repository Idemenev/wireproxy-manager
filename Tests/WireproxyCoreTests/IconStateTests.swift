import Foundation
import Testing
import WireproxyCore

/// Состояние значка и состояния соединения (data-model.md `IconState`,
/// `ConnectivityState`; FR-003, US2-26, US2-33, US2-39).
@Suite struct IconStateTests {
    static let time = Date(timeIntervalSince1970: 1_796_040_000)
    static let available = ConnectivityState.available(at: time)
    static let unavailable = ConnectivityState.unavailable(reason: .timedOut, at: time)

    @Test(arguments: [
        ProcessState.stopped, .starting, .stopping,
    ])
    func processWithoutARunningInstanceGivesTheStoppedIcon(process: ProcessState) {
        // Состояния соединения при этом значения не имеют.
        #expect(IconState(process: process, proxies: []) == .stopped)
        #expect(IconState(process: process, proxies: [.notChecked, .notChecked]) == .stopped)
        #expect(IconState(process: process, proxies: [Self.unavailable, Self.available]) == .stopped)
    }

    @Test(arguments: [ProcessFailureReason.exitCode(2), .signal(9), .unknown, .launchError])
    func failedProcessGivesTheFailedIcon(reason: ProcessFailureReason) {
        #expect(IconState(process: .failed(reason), proxies: [.notChecked]) == .failed)
        #expect(IconState(process: .failed(reason), proxies: [Self.available, Self.available]) == .failed)
    }

    @Test func runningProcessTakesTheFirstMatchingConditionInOrder() {
        func icon(_ proxies: ConnectivityState...) -> IconState { IconState(process: .running, proxies: proxies) }

        // 1. Хотя бы один проверяемый прокси недоступен.
        #expect(icon(Self.unavailable) == .unavailable)
        #expect(icon(Self.available, Self.unavailable) == .unavailable)
        #expect(icon(.checking, Self.unavailable) == .unavailable)
        #expect(icon(Self.unavailable, .checking, .checkUnavailable, Self.available) == .unavailable)
        // 2. Хотя бы один проверяемый прокси проверяется.
        #expect(icon(.checking) == .checking)
        #expect(icon(Self.available, .checking) == .checking)
        #expect(icon(.checking, .checkUnavailable, Self.available) == .checking)
        // 3. Хотя бы у одного прокси проверка недоступна.
        #expect(icon(Self.available, .checkUnavailable) == .checkUnavailable)
        // 4. Все прокси доступны.
        #expect(icon(Self.available) == .available)
        #expect(icon(Self.available, .available(at: Self.time.addingTimeInterval(60))) == .available)
        // Причина неуспешной проверки на значок не влияет.
        for reason in CheckFailureReason.allCases {
            #expect(icon(.unavailable(reason: reason, at: Self.time), Self.available) == .unavailable)
        }
    }

    @Test(arguments: [
        (ConnectivityState.unavailable(reason: .connectionFailed, at: time), IconState.unavailable),
        (.checking, .checking),
        (.available(at: time), .checkUnavailable),
        (.checkUnavailable, .checkUnavailable),
    ])
    func mixedStatesOfTwoProxiesFollowTheTable(other: ConnectivityState, icon: IconState) {
        #expect(IconState(process: .running, proxies: [.checkUnavailable, other]) == icon)
        #expect(IconState(process: .running, proxies: [other, .checkUnavailable]) == icon)
    }

    @Test func checkUnavailableOfAllProxiesIsNotTheUnavailableIcon() {
        // Значок `unavailable` появляется только при неуспешной проверке проверяемого прокси.
        #expect(IconState(process: .running, proxies: [.checkUnavailable]) == .checkUnavailable)
        #expect(IconState(process: .running, proxies: [.checkUnavailable, .checkUnavailable, .checkUnavailable]) == .checkUnavailable)
    }

    @Test func runningProcessWithoutAResultYetShowsChecking() {
        // Результата проверки ещё нет: до первого результата значок — «проверяется».
        #expect(IconState(process: .running, proxies: [.notChecked]) == .checking)
        #expect(IconState(process: .running, proxies: [Self.available, .notChecked]) == .checking)
        #expect(IconState(process: .running, proxies: []) == .checking)
        #expect(IconState.allCases.count == 6)
    }

    @Test func statesHaveTheirLabels() {
        #expect(ConnectivityState.notChecked.label == "Not checked")
        #expect(ConnectivityState.checking.label == "Checking…")
        #expect(Self.available.label == "Available")
        #expect(Self.unavailable.label == "Unavailable")
        #expect(ConnectivityState.checkUnavailable.label == "Check unavailable")
        // Проверяемый прокси — любой, кроме `checkUnavailable` (FR-073).
        let checkable: [ConnectivityState] = [.notChecked, .checking, Self.available, Self.unavailable]
        #expect(checkable.map(\.isCheckable) == [true, true, true, true])
        #expect(!ConnectivityState.checkUnavailable.isCheckable)

        #expect(ProcessState.stopped.label == "Stopped")
        #expect(ProcessState.starting.label == "Starting")
        #expect(ProcessState.running.label == "Running")
        #expect(ProcessState.stopping.label == "Stopping")
        #expect(ProcessState.failed(.exitCode(2)).label == "Failed (exit code: 2)")
        #expect(ProcessState.failed(.signal(9)).label == "Failed (signal: 9)")
        #expect(ProcessState.failed(.unknown).label == "Failed (unknown reason)")
        #expect(ProcessState.failed(.launchError).label == "Failed (launch error)")
    }
}
