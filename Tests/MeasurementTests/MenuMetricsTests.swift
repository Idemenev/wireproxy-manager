import AppKit
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Показатели при настоящем открытом меню значка (T142; SC-009, SC-012; R-13,
/// R-17, R-18). Заглушка с известной нагрузкой — половина одного ядра и
/// 150 МиБ памяти; меню значка открыто 12 секунд; сбор — `MetricsSession` с
/// `RusageReader` и системными часами, доставка — в главный поток в общих
/// режимах цикла событий, как в приложении. Проверяется: первое значение — не
/// позже 2 секунд, следующее — через 5 ± 0,5 секунды; CPU — от 40 до 60%;
/// память — в пределах 10% от 150 МиБ; время работы растёт вместе со
/// временем между обновлениями. Сравнение с системным монитором — ручной
/// сценарий T143.
///
/// Нужен пользовательский сеанс с экраном: тест выполняется только при
/// `WPM_UI_TESTS=1`. Пока меню открыто, не нажимайте клавиши и кнопки мыши.
@MainActor
final class MenuMetricsRecorder: NSObject, NSMenuDelegate {
    struct Update {
        var sinceOpen: Double
        var metrics: ProcessMetrics
        var duringMenuTracking: Bool
    }

    let clock = SystemClock()
    let menu: NSMenu
    let item: NSMenuItem
    let status: SupervisorStatus
    var session: MetricsSession?
    private(set) var openedAt: MonotonicInstant?
    private(set) var closedAfter: Double?
    private(set) var updates: [Update] = []
    private var closing: (any ClockTimer)?

    init(menu: NSMenu, item: NSMenuItem, status: SupervisorStatus) {
        self.menu = menu
        self.item = item
        self.status = status
        super.init()
        session = MetricsSession(
            reader: RusageReader(), inspector: SystemProcessInspector(), clock: clock, deliver: { block in RunLoop.main.perform(inModes: [.common], block: block) },
            onChange: { [weak self] snapshot in self?.received(snapshot) })
    }

    static func seconds(_ from: MonotonicInstant, _ to: MonotonicInstant) -> Double {
        Double(from.duration(to: to).wholeNanoseconds) / 1_000_000_000
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard openedAt == nil else { return }
        openedAt = clock.now()
        session?.menuOpened(status)
        closing = clock.schedule(after: .seconds(12)) { [weak self] in
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { self?.menu.cancelTracking() } }
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard let openedAt, closedAfter == nil else { return }
        closedAfter = Self.seconds(openedAt, clock.now())
        session?.menuClosed()
        closing?.cancel()
    }

    func forceClose() { menu.cancelTrackingWithoutAnimation() }

    private func received(_ snapshot: MetricsSnapshot?) {
        guard let openedAt, closedAfter == nil, let metrics = snapshot?.metrics else { return }
        updates.append(
            Update(
                sinceOpen: Self.seconds(openedAt, clock.now()), metrics: metrics,
                duringMenuTracking: RunLoop.current.currentMode == .eventTracking))
        item.title = String(format: "%.1f%%  %.1f MB", metrics.cpuPercent, Double(metrics.physicalFootprint) / 1_048_576)
    }
}

@Suite struct MenuMetricsTests {
    static let held = 150 * 1_048_576

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WPM_UI_TESTS"] == "1"))
    func metricsOfAKnownStubArriveWhileTheStatusMenuIsOpen() throws {
        // Заглушка — собственный процесс теста с маркером экземпляра; завершается по audit token.
        let fake = try FakeWireproxyInstallation()
        // Срок жизни с запасом (тест идёт около 20 секунд): без audit token заглушка завершится сама.
        try fake.writeControl(#"{"run": {"cpuShare": 0.5, "holdBytes": \#(Self.held), "exitAfterMilliseconds": 90000}}"#)
        let marker = UUID().uuidString
        let process = try fake.launch(environment: [OwnershipVerifier.markerVariable: marker])
        let inspector = SystemProcessInspector()
        let pid = process.processIdentifier
        // Audit token фиксируется сразу после запуска: сигнал остановки — только этому экземпляру.
        let launched = try? inspector.token(forPID: pid).get()
        defer { FakeWireproxyInstallation.stop(process, token: launched, sender: AuditTokenSignalSender()) }
        _ = try fake.waitForJournal(count: 1)
        guard let token = launched, case .success(let traits) = inspector.traits(forPID: pid) else {
            Issue.record("the stub cannot be examined")
            return
        }
        let record = InstanceRecord.launching(
            bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: marker, executablePath: traits.executablePath, listeners: [], proxies: []
        ).running(pid: pid, pidVersion: token.pidVersion, processStartTime: traits.startTime)
        let startedAt = Date(timeIntervalSince1970: Double(traits.startTime.seconds) + Double(traits.startTime.microseconds) / 1_000_000)
        let managed = ManagedProcess(
            identity: record, token: token, origin: .launched, startedAt: startedAt, listeners: [], proxies: [], output: .receiving)
        let status = SupervisorStatus(process: .running, notice: nil, isPreparingRestart: false, managed: managed)
        Thread.sleep(forTimeInterval: 1)

        NSApplication.shared.setActivationPolicy(.accessory)
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem.button?.title = "WPM metrics"
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "Waiting for metrics", action: nil, keyEquivalent: "")
        statusItem.menu = menu
        let recorder = MenuMetricsRecorder(menu: menu, item: item, status: status)
        menu.delegate = recorder

        // Запасное закрытие меню, если доставка в общих режимах не работает.
        let watchdog = Thread {
            Thread.sleep(forTimeInterval: 16)
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated { recorder.forceClose() }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        watchdog.start()

        statusItem.button?.performClick(nil)
        let limit = Date().addingTimeInterval(20)
        while recorder.openedAt != nil, recorder.closedAfter == nil, Date() < limit {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }

        let updates = recorder.updates
        print(
            "MenuMetrics: opened=\(recorder.openedAt != nil)"
                + " updates_s=\(updates.map { String(format: "%.2f", $0.sinceOpen) })"
                + " cpu=\(updates.map { String(format: "%.1f", $0.metrics.cpuPercent) })"
                + " footprint_mb=\(updates.map { String(format: "%.1f", Double($0.metrics.physicalFootprint) / 1_048_576) })"
                + " uptime_s=\(updates.map { String(format: "%.1f", $0.metrics.uptime) })"
                + " during_menu_tracking=\(updates.map(\.duringMenuTracking))"
                + " closed_after_s=\(recorder.closedAfter.map { String(format: "%.2f", $0) } ?? "none")")

        #expect(recorder.openedAt != nil, "the status item menu did not open")
        #expect((11.5...13.0).contains(recorder.closedAfter ?? 0), "the menu was not open for 12 s")
        // За 12 секунд — обновления на 1-й, 6-й и 11-й секунде, все при открытом меню.
        #expect(updates.count == 3, "expected 3 updates, got \(updates.count)")
        let allDuringTracking = updates.allSatisfy { $0.duringMenuTracking }
        #expect(allDuringTracking, "an update arrived outside menu tracking")
        if let first = updates.first { #expect(first.sinceOpen <= 2.0, "the first value arrived after \(first.sinceOpen) s") }
        for (previous, next) in zip(updates, updates.dropFirst()) {
            #expect((4.5...5.5).contains(next.sinceOpen - previous.sinceOpen), "the update period was \(next.sinceOpen - previous.sinceOpen) s")
            #expect(abs((next.metrics.uptime - previous.metrics.uptime) - (next.sinceOpen - previous.sinceOpen)) <= 0.5)
        }
        for update in updates {
            #expect((40...60).contains(update.metrics.cpuPercent), "cpu \(update.metrics.cpuPercent)")
            let ratio = Double(update.metrics.physicalFootprint) / Double(Self.held)
            #expect((0.9...1.1).contains(ratio), "footprint ratio \(ratio)")
        }
    }
}
