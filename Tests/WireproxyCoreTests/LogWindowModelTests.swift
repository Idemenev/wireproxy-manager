import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Модель окна логов (FR-034, FR-054, FR-070, FR-036; contracts/ui.md, «Окно
/// логов»; сценарии 1, 2, 19, 21, 22 истории 3).
@Suite struct LogWindowModelTests {
    typealias Harness = SchedulerHarness

    static func record(_ index: Int, _ source: LogSource = .wireproxy) -> StoredLogRecord {
        StoredLogRecord(timestamp: Date(timeIntervalSince1970: 1_796_299_588 + Double(index)), source: source, text: Data("line \(index)".utf8))
    }

    static let stopped = SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil)
    static let launched = Harness.status(.running, origin: .launched)
    static var adopted: SupervisorStatus {
        var status = Harness.status(.running, origin: .adopted)
        status.managed?.output = .unavailableUntilRestart
        return status
    }

    @Test func theLatest500RecordsAreShown() {
        let model = LogWindowModel(storage: .available, records: (0..<700).map { Self.record($0) }, status: Self.stopped)
        #expect(model.records.count == 500)
        #expect(model.records.first == Self.record(200))
        #expect(model.records.last == Self.record(699))
        #expect(model.statusLine == nil)
    }

    @Test func allRecordsAreShownWhenThereAreFewer() {
        let model = LogWindowModel(storage: .available, records: (0..<3).map { Self.record($0) }, status: Self.launched)
        #expect(model.records == (0..<3).map { Self.record($0) })
    }

    @Test func newRecordsAreAddedWhileTheWindowIsOpenAndTheOldestLeave() {
        var model = LogWindowModel(storage: .available, records: (0..<500).map { Self.record($0) }, status: Self.launched)
        model.append(Self.record(500, .manager))
        model.append(Self.record(501))
        #expect(model.records.count == 500)
        #expect(model.records.first == Self.record(2))
        #expect(model.records.suffix(2) == [Self.record(500, .manager), Self.record(501)])
    }

    @Test func anAdoptedProcessShowsThatItsLogsAreUnavailableUntilRestart() {
        var model = LogWindowModel(storage: .available, records: [Self.record(0)], status: Self.adopted)
        #expect(model.statusLine == "Wireproxy logs unavailable until process restart.")
        // Прежние записи видны; строка новыми записями не вытесняется.
        #expect(model.records == [Self.record(0)])
        for index in 1...600 { model.append(Self.record(index, .manager)) }
        #expect(model.statusLine == "Wireproxy logs unavailable until process restart.")

        // Перезапуск пользователем: новый процесс запущен этим сеансом — строки нет.
        model.update(Self.launched)
        #expect(model.statusLine == nil)
        // Процесс восстановлен и остановлен: процесса нет — строки нет.
        model.update(Self.adopted)
        model.update(Self.stopped)
        #expect(model.statusLine == nil)
    }

    @Test func withUnavailableStorageOnlyTheStorageLineIsShown() {
        var model = LogWindowModel(storage: .unavailable, records: [Self.record(0)], status: Self.adopted)
        #expect(model.statusLine == "Logs unavailable: log storage could not be secured.")
        #expect(model.records.isEmpty)
        model.append(Self.record(1))
        model.update(Self.launched)
        #expect(model.records.isEmpty)
        #expect(model.statusLine == "Logs unavailable: log storage could not be secured.")
    }

    @Test func aLineShowsLocalTimeSourceAndText() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Moscow"))
        let wireproxy = StoredLogRecord(
            timestamp: Date(timeIntervalSince1970: 1_796_299_588.512), source: .wireproxy, text: Data("peer - Sending handshake".utf8))
        #expect(LogWindowModel.line(wireproxy, timeZone: zone) == "2026-12-03 15:06:28  wireproxy  peer - Sending handshake")
        let manager = StoredLogRecord(timestamp: wireproxy.timestamp, source: .manager, text: Data("Configuration validated".utf8))
        #expect(LogWindowModel.line(manager, timeZone: zone) == "2026-12-03 15:06:28  manager    Configuration validated")
        // Неверные последовательности UTF-8 показываются знаком подстановки, остальные байты — как есть.
        let bytes = StoredLogRecord(timestamp: wireproxy.timestamp, source: .wireproxy, text: Data([0x61, 0xFF, 0x62]))
        #expect(LogWindowModel.line(bytes, timeZone: zone) == "2026-12-03 15:06:28  wireproxy  a\u{FFFD}b")
    }
}
