import AppKit
import Testing
import WireproxyCore
import WireproxySystem

/// Ранняя проверка 6 (quickstart.md, R-13), сокращённый вид: приходят ли
/// обновления, пока открыто настоящее меню значка.
///
/// Тест открывает меню значка на 12 секунд. Таймер порта часов (`SystemClock`)
/// срабатывает в очереди часов; обновление доставляется в главный поток в
/// общих режимах цикла событий и меняет пункт меню. Проверяется: первое
/// обновление — не позже 2 секунд после открытия, следующие — через 5 ± 0,5
/// секунды.
///
/// Нужен пользовательский сеанс с экраном, поэтому тест выполняется только при
/// `WPM_UI_TESTS=1`. Пока меню открыто, не нажимайте клавиши и кнопки мыши:
/// меню закроется раньше, и проверка не пройдёт.
@MainActor
final class MenuTrackingRecorder: NSObject, NSMenuDelegate {
    static let firstUpdateDelay: Duration = .seconds(1)
    static let updatePeriod: Duration = .seconds(5)
    static let openDuration: Duration = .seconds(12)

    struct Update {
        var sinceOpen: Duration
        var duringMenuTracking: Bool
    }

    private let clock: SystemClock
    private let menu: NSMenu
    private let item: NSMenuItem
    private var timers: [any ClockTimer] = []

    private(set) var openedAt: MonotonicInstant?
    private(set) var closedAfter: Duration?
    private(set) var updates: [Update] = []

    init(clock: SystemClock, menu: NSMenu, item: NSMenuItem) {
        self.clock = clock
        self.menu = menu
        self.item = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard openedAt == nil else { return }
        let opened = clock.now()
        openedAt = opened
        scheduleUpdate(at: opened.advanced(by: Self.firstUpdateDelay))
        schedule(at: opened.advanced(by: Self.openDuration)) { recorder in
            recorder.menu.cancelTracking()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard let openedAt, closedAfter == nil else { return }
        closedAfter = openedAt.duration(to: clock.now())
        timers.forEach { $0.cancel() }
        timers.removeAll()
    }

    /// Запасное закрытие меню.
    func forceClose() {
        menu.cancelTrackingWithoutAnimation()
    }

    private func scheduleUpdate(at deadline: MonotonicInstant) {
        schedule(at: deadline) { recorder in
            guard let openedAt = recorder.openedAt, recorder.closedAfter == nil else { return }
            recorder.updates.append(
                Update(
                    sinceOpen: openedAt.duration(to: recorder.clock.now()),
                    duringMenuTracking: RunLoop.current.currentMode == .eventTracking))
            recorder.item.title = "Update \(recorder.updates.count)"
            // Следующее обновление — от срока предыдущего, а не от времени доставки.
            recorder.scheduleUpdate(at: deadline.advanced(by: Self.updatePeriod))
        }
    }

    /// Таймер порта часов; действие доставляется в главный поток в общих режимах цикла событий.
    private func schedule(at deadline: MonotonicInstant, _ action: @escaping @MainActor (MenuTrackingRecorder) -> Void) {
        let timer = clock.schedule(at: deadline) { [weak self] in
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    action(self)
                }
            }
        }
        timers.append(timer)
    }
}

@Suite struct MenuTrackingTests {
    static func seconds(_ duration: Duration) -> Double {
        Double(duration.wholeNanoseconds) / 1_000_000_000
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WPM_UI_TESTS"] == "1"))
    func updatesArriveWhileTheStatusMenuIsOpen() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem.button?.title = "WPM test"

        let menu = NSMenu()
        let item = menu.addItem(withTitle: "Waiting for the first update", action: nil, keyEquivalent: "")
        statusItem.menu = menu
        let recorder = MenuTrackingRecorder(clock: SystemClock(), menu: menu, item: item)
        menu.delegate = recorder

        // Запасное закрытие: если доставка в общих режимах не работает, меню
        // не останется открытым навсегда.
        let watchdog = Thread {
            Thread.sleep(forTimeInterval: 16)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { recorder.forceClose() }
            }
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated { recorder.forceClose() }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        watchdog.start()

        // Открытие меню значка; вызов возвращается после закрытия меню.
        statusItem.button?.performClick(nil)
        let limit = Date().addingTimeInterval(20)
        while recorder.openedAt != nil, recorder.closedAfter == nil, Date() < limit {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }

        let times = recorder.updates.map { Self.seconds($0.sinceOpen) }
        print(
            "MenuTracking: opened=\(recorder.openedAt != nil)"
                + " updates_s=\(times.map { String(format: "%.2f", $0) })"
                + " during_menu_tracking=\(recorder.updates.map(\.duringMenuTracking))"
                + " closed_after_s=\(recorder.closedAfter.map { String(format: "%.2f", Self.seconds($0)) } ?? "none")")

        #expect(recorder.openedAt != nil, "the status item menu did not open")
        // Меню оставалось открытым все 12 секунд: его не закрыли раньше и не закрыл запасной таймер.
        let closedAfter = recorder.closedAfter.map(Self.seconds) ?? 0
        #expect((11.5...13.0).contains(closedAfter), "the menu was open for \(closedAfter) s instead of 12 s")

        // За 12 секунд — обновления на 1-й, 6-й и 11-й секунде.
        #expect(times.count == 3, "expected 3 updates while the menu was open, got \(times)")
        let allDuringTracking = recorder.updates.allSatisfy { $0.duringMenuTracking }
        #expect(allDuringTracking, "an update arrived outside menu tracking")
        if let first = times.first {
            #expect(first <= 2.0, "the first update arrived after \(first) s")
        }
        for (previous, next) in zip(times, times.dropFirst()) {
            #expect((4.5...5.5).contains(next - previous), "the update period was \(next - previous) s")
        }
    }
}
