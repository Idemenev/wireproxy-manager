import Darwin
import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxyManagerApp
import WireproxySystem

/// Окно логов на настоящем хранилище во временном каталоге (FR-034, FR-035):
/// предел хранения важнее числа показанных записей. Окно на экран не выводится.
@MainActor
@Suite struct LogWindowTests {
    static let stopped = SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil)

    static func shown(_ window: LogWindowController) -> [StoredLogRecord] {
        (Mirror(reflecting: window).descendant("model", "some", "records") as? [StoredLogRecord]) ?? []
    }

    /// Регрессия ревью US3 (блокер 4): записи сегмента, удалённого ради предела
    /// 10 000 000 байт, оставались в открытом окне.
    @Test func recordsOfARemovedSegmentLeaveTheOpenWindow() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-window")
        let feed = LogFeed {}
        let store = SegmentedLogStore(logs: directory.url.appendingPathComponent("Logs")) { event in feed.received(event) }
        store.appendOutputLine(Data("first".utf8), receivedAt: Date())
        let window = LogWindowController(store: store, feed: feed)
        window.load(status: Self.stopped)
        #expect(Self.shown(window).map(\.text) == [Data("first".utf8)])

        // Крупные записи: меньше 500 штук занимают больше 10 000 000 байт, и первый сегмент удаляется.
        for index in 0..<200 { store.appendOutputLine(Data("big \(index) ".utf8) + Data(repeating: 0x61, count: 60_000), receivedAt: Date()) }
        #expect(!FileManager.default.fileExists(atPath: directory.url.appendingPathComponent("Logs/log-1.jsonl").path))
        window.deliverNewRecords()

        let shown = Self.shown(window)
        #expect(!shown.contains { $0.text == Data("first".utf8) })
        #expect(shown == store.latestRecords(limit: 500))
        window.unload()
    }

    /// Сегмент с записью и заполнением до `size` байт; права 0600.
    static func segment(_ url: URL, record text: String, size: Int) throws {
        var data = LogRecord(timestamp: Date(timeIntervalSince1970: 1_796_299_588), source: .wireproxy, text: Data(text.utf8)).encodedLine()
        while data.count < size { data += Data((String(repeating: "x", count: min(999, size - data.count - 1)) + "\n").utf8) }
        try data.write(to: url)
        chmod(url.path, 0o600)
    }

    static func big(_ index: Int) -> Data { Data("big \(index) ".utf8) + Data(repeating: 0x61, count: 60_000) }

    /// Регрессия целевого ревью US3 №4: удалён сегмент, у оставшегося тот же
    /// номер (`log-01.jsonl` и `log-1.jsonl`) — окно должно обновиться.
    @Test func aRemovedSegmentWithTheSameNumberAsTheNextOneLeavesTheWindow() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-window")
        let logs = directory.url.appendingPathComponent("Logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Self.segment(logs.appendingPathComponent("log-01.jsonl"), record: "first", size: 999_000)
        try Self.segment(logs.appendingPathComponent("log-1.jsonl"), record: "second", size: 100)
        let feed = LogFeed {}
        let store = SegmentedLogStore(logs: logs) { event in feed.received(event) }
        let window = LogWindowController(store: store, feed: feed)
        window.load(status: Self.stopped)
        #expect(Self.shown(window).map(\.text) == [Data("first".utf8), Data("second".utf8)])

        // Пишется, пока не удалён ровно `log-01.jsonl`.
        var index = 0
        while FileManager.default.fileExists(atPath: logs.appendingPathComponent("log-01.jsonl").path), index < 400 {
            store.appendOutputLine(Self.big(index), receivedAt: Date())
            index += 1
        }
        #expect(FileManager.default.fileExists(atPath: logs.appendingPathComponent("log-1.jsonl").path))
        window.deliverNewRecords()

        #expect(!Self.shown(window).contains { $0.text == Data("first".utf8) })
        #expect(Self.shown(window) == store.latestRecords(limit: 500))
        window.unload()
    }

    /// Регрессия целевого ревью US3 №4: ротация выполнена частично — один
    /// сегмент удалён, следующий удалить нельзя, новая запись отклонена.
    /// Окно всё равно узнаёт об удалении.
    @Test func aPartialRotationWithARejectedRecordUpdatesTheWindow() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-window")
        let logs = directory.url.appendingPathComponent("Logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // 11 сегментов, 9 999 080 байт: маленький с записью, неудаляемый, восемь полных, почти полный.
        try Self.segment(logs.appendingPathComponent("log-1.jsonl"), record: "first", size: 80)
        let blocked = logs.appendingPathComponent("log-2.jsonl")
        try Self.segment(blocked, record: "second", size: 1_000_000)
        for number in 3...10 { try Self.segment(logs.appendingPathComponent("log-\(number).jsonl"), record: "full \(number)", size: 1_000_000) }
        try Self.segment(logs.appendingPathComponent("log-11.jsonl"), record: "last", size: 999_000)
        #expect(chflags(blocked.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(blocked.path, 0) }
        let feed = LogFeed {}
        let store = SegmentedLogStore(logs: logs) { event in feed.received(event) }
        let window = LogWindowController(store: store, feed: feed)
        window.load(status: Self.stopped)
        #expect(Self.shown(window).first?.text == Data("first".utf8))

        // Новому сегменту нужно место: `log-1.jsonl` удаляется, `log-2.jsonl` — нет; запись отклонена.
        store.appendOutputLine(Self.big(0), receivedAt: Date())
        #expect(!FileManager.default.fileExists(atPath: logs.appendingPathComponent("log-1.jsonl").path))
        #expect(!store.latestRecords(limit: 500).contains { $0.text == Self.big(0) })
        window.deliverNewRecords()

        #expect(!Self.shown(window).contains { $0.text == Data("first".utf8) })
        #expect(Self.shown(window) == store.latestRecords(limit: 500))
        window.unload()
    }
}
