import Darwin
import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Хранилище сегментов (FR-033, FR-035; contracts/storage.md): сегменты до
/// 1 000 000 байт, всего до 10 000 000 байт с удалением старейшего сегмента;
/// записи доступны после пересоздания хранилища; запись добавляется целиком.
/// Только временный каталог.
@Suite struct SegmentedLogStoreTests {
    static func sizes(_ logs: URL) throws -> [String: Int] {
        var result: [String: Int] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: logs.path) {
            let attributes = try FileManager.default.attributesOfItem(atPath: logs.appendingPathComponent(name).path)
            result[name] = (attributes[.size] as? NSNumber)?.intValue ?? 0
        }
        return result
    }

    /// Строка вывода `index` длиной около 10 000 байт.
    static func line(_ index: Int) -> Data { Data("line \(index) ".utf8 + Data(repeating: 0x61, count: 10_000)) }

    @Test func segmentsStayWithinOneMillionBytes() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        let store = SegmentedLogStore(logs: logs)
        for index in 0..<300 { store.appendOutputLine(Self.line(index), receivedAt: Date()) }

        let sizes = try Self.sizes(logs)
        #expect(sizes.count >= 3)
        #expect(sizes.values.allSatisfy { $0 <= SegmentedLogStore.segmentLimit })
        #expect(sizes.keys.allSatisfy { $0.hasPrefix("log-") && $0.hasSuffix(".jsonl") })
    }

    @Test func theTotalStaysWithinTenMillionBytesAndTheOldestSegmentIsRemoved() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        let store = SegmentedLogStore(logs: logs)
        for index in 0..<1_300 { store.appendOutputLine(Self.line(index), receivedAt: Date()) }

        let sizes = try Self.sizes(logs)
        #expect(sizes.values.reduce(0, +) <= SegmentedLogStore.totalLimit)
        #expect(sizes["log-1.jsonl"] == nil)
        // Новые записи сохранены и видны.
        let latest = store.latestRecords(limit: 2)
        #expect(latest.map { String(decoding: $0.text.prefix(10), as: UTF8.self) } == ["line 1298 ", "line 1299 "])
    }

    @Test func recordsAreAvailableAfterTheStoreIsCreatedAgain() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        do {
            let store = SegmentedLogStore(logs: logs)
            store.appendOutputLine(Data("from wireproxy".utf8), receivedAt: Date())
            store.appendMessage(.configurationValidated, createdAt: Date())
        }
        let again = SegmentedLogStore(logs: logs)
        let records = again.latestRecords(limit: 500)
        #expect(records.map(\.source) == [.wireproxy, .manager])
        #expect(records.map(\.text) == [Data("from wireproxy".utf8), Data("Configuration validated".utf8)])
    }

    @Test func theLatestRecordsComeFromSeveralSegmentsInOrder() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let store = SegmentedLogStore(logs: directory.url.appendingPathComponent("Logs"))
        for index in 0..<250 { store.appendOutputLine(Self.line(index), receivedAt: Date()) }

        let latest = store.latestRecords(limit: 150)
        #expect(latest.count == 150)
        #expect(latest.first.map { String(decoding: $0.text.prefix(9), as: UTF8.self) } == "line 100 ")
        #expect(latest.last.map { String(decoding: $0.text.prefix(9), as: UTF8.self) } == "line 249 ")
    }

    @Test func anUnfinishedLineLeftInASegmentDoesNotSpoilTheNextRecords() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        do {
            let store = SegmentedLogStore(logs: logs)
            store.appendOutputLine(Data("before".utf8), receivedAt: Date())
        }
        // Конец сегмента — оборванная запись, например после отказа диска.
        let handle = try FileHandle(forWritingTo: logs.appendingPathComponent("log-1.jsonl"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"t":"2026-12-03T12:00:00.000Z","s":"wirep"#.utf8))
        try handle.close()

        let store = SegmentedLogStore(logs: logs)
        store.appendOutputLine(Data("after".utf8), receivedAt: Date())
        #expect(store.latestRecords(limit: 10).map(\.text) == [Data("before".utf8), Data("after".utf8)])
    }

    static let fixedTime = Date(timeIntervalSince1970: 1_796_299_588.512)

    /// Регрессия ревью US3 (блокер 2): если старейший сегмент удалить не удалось,
    /// он выпадал из учёта, и на диске оказывалось больше 10 000 000 байт.
    @Test func whenTheOldestSegmentCannotBeRemovedTheNewRecordIsLostAndTheLimitHolds() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        let first = logs.appendingPathComponent("log-1.jsonl")
        defer { chflags(first.path, 0) }
        let store = SegmentedLogStore(logs: logs)
        for index in 0..<150 { store.appendOutputLine(Self.line(index), receivedAt: Date()) }
        // Старейший сегмент заполнен и закрыт для записи; удалить его система не даст.
        #expect(chflags(first.path, UInt32(UF_IMMUTABLE)) == 0)
        for index in 150..<1_300 { store.appendOutputLine(Self.line(index), receivedAt: Date()) }

        let sizes = try Self.sizes(logs)
        #expect(sizes["log-1.jsonl"] != nil)
        #expect(sizes.values.reduce(0, +) <= SegmentedLogStore.totalLimit)
    }

    /// Регрессия ревью US3 (блокер 2): перевод строки, завершающий оборванную
    /// запись, не учитывался — сегмент превышал 1 000 000 байт.
    @Test func theSeparatorAfterAnUnfinishedLineCountsTowardsTheSegmentLimit() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let text = Data("next".utf8)
        let line = LogRecord(timestamp: Self.fixedTime, source: .wireproxy, text: text).encodedLine()
        // Сегмент без завершающего перевода строки: запись помещается ровно, разделитель — уже нет.
        try Data(repeating: 0x61, count: SegmentedLogStore.segmentLimit - line.count).write(to: logs.appendingPathComponent("log-1.jsonl"))

        let store = SegmentedLogStore(logs: logs)
        store.appendOutputLine(text, receivedAt: Self.fixedTime)

        let sizes = try Self.sizes(logs)
        #expect(sizes.values.allSatisfy { $0 <= SegmentedLogStore.segmentLimit }, "\(sizes)")
        #expect(store.latestRecords(limit: 5).map(\.text) == [text])
    }

    /// Регрессия ревью US3 (блокер 2): хранилище сверх предела, оставшееся от
    /// прежней работы, приводится к пределам при создании хранилища.
    @Test func aStorageOverTheLimitIsBroughtWithinItAtStart() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let segment = Data(repeating: 0x61, count: 999_999) + Data([0x0A])
        for number in 1...12 { try segment.write(to: logs.appendingPathComponent("log-\(number).jsonl")) }
        // Множество мелких сегментов: число сегментов тоже ограничено.
        for number in 13...40 {
            try Self.line(number).prefix(0).write(to: logs.appendingPathComponent("log-\(number).jsonl"))
        }

        let store = SegmentedLogStore(logs: logs)
        #expect(store.state == .available)
        let sizes = try Self.sizes(logs)
        #expect(sizes.values.reduce(0, +) <= SegmentedLogStore.totalLimit)
        #expect(sizes.count <= SegmentedLogStore.segmentCountLimit)
        #expect(sizes["log-40.jsonl"] != nil)
    }

    /// Сегменты из строк `a` с переводом строки в конце; последний — без него, если `unfinished`.
    static func fill(_ logs: URL, _ sizes: [Int], unfinishedLast: Bool) throws {
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (index, size) in sizes.enumerated() {
            var data = Data(repeating: 0x61, count: size)
            if !(unfinishedLast && index == sizes.count - 1) { data[size - 1] = 0x0A }
            let url = logs.appendingPathComponent("log-\(index + 1).jsonl")
            try data.write(to: url)
            chmod(url.path, 0o600)
        }
    }

    /// Регрессия целевого ревью US3 №2: ровно 10 000 000 байт, последний сегмент
    /// с оборванной строкой, старейший удалить нельзя. Разделитель дописывался
    /// до попытки освободить место, и хранилище вырастало на байт.
    @Test func atTheLimitWithAnUnremovableSegmentTheStorageDoesNotGrow() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        // 1 000 000 + 9 × 999 000 + 9 000 = 10 000 000 байт, 11 сегментов.
        try Self.fill(logs, [1_000_000] + Array(repeating: 999_000, count: 9) + [9_000], unfinishedLast: true)
        let first = logs.appendingPathComponent("log-1.jsonl")
        #expect(chflags(first.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(first.path, 0) }

        let store = SegmentedLogStore(logs: logs)
        store.appendOutputLine(Data("next".utf8), receivedAt: Self.fixedTime)

        let sizes = try Self.sizes(logs)
        #expect(sizes.values.reduce(0, +) == SegmentedLogStore.totalLimit)
        #expect(sizes.count == 11)
    }

    /// Регрессия целевого ревью US3 №2: сегмент больше предела оставался после восстановления.
    @Test func aSegmentOverTheLimitIsRemovedAtStart() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        try Self.fill(logs, [1_000_001, 500], unfinishedLast: false)

        let store = SegmentedLogStore(logs: logs)
        store.appendOutputLine(Data("next".utf8), receivedAt: Self.fixedTime)

        let sizes = try Self.sizes(logs)
        #expect(sizes.values.allSatisfy { $0 <= SegmentedLogStore.segmentLimit }, "\(sizes)")
        #expect(sizes["log-1.jsonl"] == nil)
        #expect(store.latestRecords(limit: 5).map(\.text) == [Data("next".utf8)])
    }

    /// Регрессия целевого ревью US3 №2: привести хранилище к пределам нельзя —
    /// запись не продолжается, файлы не меняются.
    @Test func whenTheStorageCannotBeBroughtWithinTheLimitsNothingIsWritten() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        try Self.fill(logs, [1_000_001, 500], unfinishedLast: false)
        let oversized = logs.appendingPathComponent("log-1.jsonl")
        #expect(chflags(oversized.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(oversized.path, 0) }

        let store = SegmentedLogStore(logs: logs)
        store.appendOutputLine(Data("next".utf8), receivedAt: Self.fixedTime)
        store.appendMessage(.configurationValidated, createdAt: Self.fixedTime)

        #expect(try Self.sizes(logs) == ["log-1.jsonl": 1_000_001, "log-2.jsonl": 500])
    }

    /// Регрессия после третьего ревью US3 (замечание 1): запись легла в файл
    /// частично, и вернуть сегмент к прежнему размеру не удалось. Учёт размера
    /// больше недостоверен — запись выключается до следующего запуска.
    @Test func afterAPartialWriteThatCannotBeUndoneNothingMoreIsWritten() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        /// 0 — диск в порядке; 1 — следующий вызов записывает половину; 2 — следующий вызов — ошибка.
        let failing = Mutex(0)
        let files = SegmentedLogStore.FileOperations(
            write: { file, buffer in
                switch failing.withLock({ step -> Int in
                    defer { if step > 0 { step = step == 1 ? 2 : 0 } }
                    return step
                }) {
                case 1: return Darwin.write(file, buffer.baseAddress, buffer.count / 2)
                case 2:
                    errno = EIO
                    return -1
                default: return Darwin.write(file, buffer.baseAddress, buffer.count)
                }
            },
            truncate: { _, _ in
                errno = EIO
                return -1
            })
        let store = SegmentedLogStore(logs: logs, files: files)
        store.appendOutputLine(Data("first".utf8), receivedAt: Self.fixedTime)
        let segment = logs.appendingPathComponent("log-1.jsonl")
        let before = try Data(contentsOf: segment)

        failing.withLock { $0 = 1 }
        store.appendOutputLine(Data("torn \(String(repeating: "x", count: 100))".utf8), receivedAt: Self.fixedTime)
        let torn = try Data(contentsOf: segment)
        #expect(torn.count > before.count)

        // Диск снова в порядке, но учёт размера недостоверен: записей больше нет.
        store.appendOutputLine(Data("after".utf8), receivedAt: Self.fixedTime)
        store.appendMessage(.configurationValidated, createdAt: Self.fixedTime)
        #expect(try Data(contentsOf: segment) == torn)
        #expect(try Self.sizes(logs).count == 1)
    }

    /// Регрессия ревью US3 (блокер 2): сегмент больше предела читался целиком.
    /// Читается не больше 1 000 000 последних байт: начало такого сегмента не
    /// показывается. Сегмент больше предела остаётся, только если его не удалось удалить.
    @Test func onlyTheTailOfAnOversizedSegmentIsRead() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let head = LogRecord(timestamp: Self.fixedTime, source: .wireproxy, text: Data("head".utf8)).encodedLine()
        let tail = LogRecord(timestamp: Self.fixedTime, source: .wireproxy, text: Data("tail".utf8)).encodedLine()
        let junk = Data((String(repeating: "x", count: 999) + "\n").utf8)
        var content = head
        for _ in 0..<1_500 { content += junk }
        content += tail
        let oversized = logs.appendingPathComponent("log-1.jsonl")
        try content.write(to: oversized)
        // Удалить сегмент при восстановлении нельзя: запись выключена, чтение ограничено.
        chmod(oversized.path, 0o600)
        #expect(chflags(oversized.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(oversized.path, 0) }

        let records = SegmentedLogStore(logs: logs).latestRecords(limit: 500)
        #expect(records.map(\.text) == [Data("tail".utf8)])
    }

    @Test func everySavedRecordIsReportedWithTheReplacementApplied() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let seen = Mutex<[StoredLogRecord]>([])
        let store = SegmentedLogStore(logs: directory.url.appendingPathComponent("Logs")) { event in
            if case .appended(let record, _) = event { seen.withLock { $0.append(record) } }
        }
        store.appendOutputLine(Data("short".utf8), receivedAt: Date())
        store.appendOutputLine(Data(repeating: 0x22, count: 40_000), receivedAt: Date())

        let texts = seen.withLock { $0.map(\.text) }
        #expect(texts == [Data("short".utf8), Data(LineAssembler.omittedText.utf8)])
        #expect(store.latestRecords(limit: 10).map(\.text) == texts)
    }

    /// Окно логов при открытии берёт снимок и дополняется только записями после него:
    /// место записи говорит, вошла ли она в снимок.
    @Test func aSnapshotTellsWhichSavedRecordsItAlreadyHas() throws {
        let directory = try TemporaryDirectory(prefix: "wpm-segments")
        let logs = directory.url.appendingPathComponent("Logs")
        do {
            let earlier = SegmentedLogStore(logs: logs)
            earlier.appendOutputLine(Data("from the previous run".utf8), receivedAt: Date())
        }
        let positions = Mutex<[LogPosition]>([])
        let store = SegmentedLogStore(logs: logs) { event in
            if case .appended(_, let position) = event { positions.withLock { $0.append(position) } }
        }
        store.appendOutputLine(Data("first".utf8), receivedAt: Date())
        store.appendMessage(.configurationValidated, createdAt: Date())

        let snapshot = store.snapshot(limit: 500)
        #expect(snapshot.records.map(\.text) == [Data("from the previous run".utf8), Data("first".utf8), Data("Configuration validated".utf8)])
        store.appendOutputLine(Data("after".utf8), receivedAt: Date())
        let seen = positions.withLock { $0 }
        #expect(seen.count == 3)
        #expect(seen == seen.sorted())
        #expect(seen.prefix(2).allSatisfy { $0 <= snapshot.through })
        #expect(seen[2] > snapshot.through)
    }
}
