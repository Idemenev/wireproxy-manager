import AppKit
import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxyManagerApp
import WireproxySystem

/// Открытие окна логов (SC-008, R-17, T146): от команды View Logs до окна,
/// показанного на экране с записями, при хранилище, заполненном до 10 МБ, —
/// не больше 1 секунды.
///
/// Приложение собрано так же, как при запуске (`Composition.assemble`), во
/// временном каталоге; хранилище заполнено до запуска по фактическому размеру
/// сегментов. Отсчёт — от вызова команды пункта меню View Logs, то есть от
/// входа в её общий обработчик; конец — окно видно на экране и в нём показана
/// известная запись, добавленная последней. Записи искусственные.
///
/// Запуск — в сеансе с экраном, в релизной конфигурации:
///   WPM_UI_TESTS=1 swift test -c release --filter LogWindowTimingTests
@Suite struct LogWindowTimingTests {
    static let budget = 1.0
    /// Хранилище считается заполненным до 10 МБ с этого объёма сегментов:
    /// предел — 10 000 000 байт, сверх него удаляется старейший сегмент.
    static let filled = 9_900_000

    /// Суммарный размер сегментов `Logs/` по файлам.
    static func storedBytes(_ logs: URL) throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: logs.path).reduce(0) { total, name in
            total + ((try FileManager.default.attributesOfItem(atPath: logs.appendingPathComponent(name).path)[.size] as? Int) ?? 0)
        }
    }

    /// Заполняет хранилище `logs` до 10 МБ по фактическому размеру сегментов;
    /// последняя запись — `marker`. Возвращает размер сегментов.
    static func fill(_ logs: URL, endingWith marker: String) throws -> Int {
        let filler = SegmentedLogStore(logs: logs)
        guard filler.state == .available else { return 0 }
        let line = Data((String(repeating: "x", count: 999) + "\n").utf8)
        var appended = 0
        while try storedBytes(logs) < filled, appended < 40_000 {
            for _ in 0..<50 {
                filler.appendOutputLine(line, receivedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(appended)))
                appended += 1
            }
        }
        filler.appendOutputLine(Data((marker + "\n").utf8), receivedAt: Date(timeIntervalSince1970: 1_800_100_000))
        return try storedBytes(logs)
    }

    /// Регрессия (ревью Polish №1, замечание 3): прежняя подготовка — 10 500
    /// записей — оставляла после ротации 9 141 696 байт. Подготовка доводит хранилище
    /// до 10 МБ по фактическому размеру сегментов, известная запись — последняя.
    /// Без экрана: окно не открывается.
    @Test func theStoreIsFilledToItsLimitWithTheMarkerLast() throws {
        let temporary = try TemporaryDirectory(prefix: "wpm-log-fill")
        let logs = temporary.url.appendingPathComponent("Logs", isDirectory: true)
        let marker = "wpm-log-window-timing-\(UUID().uuidString)"
        let bytes = try Self.fill(logs, endingWith: marker)
        #expect(bytes >= Self.filled && bytes <= SegmentedLogStore.totalLimit, "\(bytes) bytes")
        let last = SegmentedLogStore(logs: logs).latestRecords(limit: 1).first
        #expect(last.map { String(decoding: $0.text, as: UTF8.self) } == marker + "\n")
    }

    /// Первое текстовое поле окна с записями.
    @MainActor
    static func textView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView { return text }
        for child in view.subviews { if let found = textView(in: child) { return found } }
        return nil
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WPM_UI_TESTS"] == "1"), .timeLimit(.minutes(5)))
    func theLogWindowOpensWithinOneSecondWithAFullStore() throws {
        let temporary = try TemporaryDirectory(prefix: "wpm-log-window")
        let directory = AppDirectory(url: temporary.url.appendingPathComponent("app", isDirectory: true))
        try directory.prepare()
        let marker = "wpm-log-window-timing-\(UUID().uuidString)"
        let bytes = try Self.fill(directory.logsURL, endingWith: marker)
        try #require(bytes >= Self.filled, "the store holds only \(bytes) bytes")

        // Приложение — как при запуске, с хранилищем этого каталога.
        NSApplication.shared.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        let composition = try #require(Mirror(reflecting: delegate).descendant("composition") as? Composition)
        composition.assemble(directory: directory, store: FakeSettingsStore())
        let viewLogs = try #require(
            Mirror(reflecting: composition).descendant("statusItem", "some", "items", "some", "viewLogs") as? NSMenuItem)
        let action = try #require(viewLogs.action)

        // Команда View Logs — через пункт меню и его общий обработчик.
        let started = ContinuousClock.now
        #expect(NSApplication.shared.sendAction(action, to: viewLogs.target, from: viewLogs))
        var window: NSWindow?
        var shown = false
        let limit = Date().addingTimeInterval(10)
        while !shown, Date() < limit {
            window = (Mirror(reflecting: composition).descendant("logWindow", "some") as? NSWindowController)?.window
            if let window, window.isVisible, window.occlusionState.contains(.visible),
                Self.textView(in: window.contentView)?.string.contains(marker) == true
            {
                shown = true
                break
            }
            // События AppKit разбираются, как в работающем приложении: в тесте
            // цикл приложения не запущен, а без разбора событий оконного
            // сервера `occlusionState` не получает `.visible` (T146, исходный FAIL).
            if let event = NSApplication.shared.nextEvent(
                matching: .any, until: Date().addingTimeInterval(0.005), inMode: .default, dequeue: true)
            {
                NSApplication.shared.sendEvent(event)
            }
        }
        let elapsed = ContinuousClock.now - started
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        defer { window?.close() }

        print(
            "LogWindowTiming: store_bytes=\(bytes) shown=\(shown) opened_s=\(String(format: "%.3f", seconds))"
                + " budget_s=\(Self.budget)")
        #expect(shown, "the log window with the last record was not shown")
        #expect(seconds <= Self.budget, "the log window opened after \(seconds) s")
    }
}
