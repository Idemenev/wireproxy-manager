import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Записи лога от вывода процесса и от приложения (FR-033, FR-052, FR-055,
/// SC-015; R-14, R-26; сценарии 5, 6, 33 истории 3).
///
/// Записи о неудачной проверке с причиной, об ошибке запуска и
/// `Configuration validated` создаются через порт `LogStore` с US1 и US2 и
/// уже закреплены: `CheckSchedulerTests` (запись с причиной и кодом),
/// `LaunchSequenceTests` (`Configuration validated`, источник `manager`),
/// `SupervisorTests` (ошибка запуска). Здесь — то, что добавляет история 3.
@Suite struct ManagerRecordsTests {
    typealias Harness = SchedulerHarness

    /// Хранилище, которое ничего не принимает: так выглядит недоступное хранилище для ядра.
    struct UnavailableLogStore: LogStore {
        func appendOutputLine(_ line: Data, receivedAt: Date) {}
        func appendMessage(_ message: DiagnosticMessage, createdAt: Date) {}
        func latestRecords(limit: Int) -> [StoredLogRecord] { [] }
    }

    static func feed(_ pipeline: LogPipeline, _ bytes: Data) {
        bytes.withUnsafeBytes { pipeline.consume(datagram: $0) }
    }

    // MARK: - Вывод процесса

    @Test func outputIsSavedAsWireproxyRecordsWithoutChangingTheText() {
        let store = FakeLogStore()
        let clock = FakeClock()
        let pipeline = LogPipeline(store: store, state: .available, clock: clock)
        let notUTF8 = Data([0x66, 0xFF, 0xFE, 0x09, 0x67])

        Self.feed(pipeline, Data("peer(AbCd…WxYz) - Sending ".utf8))
        Self.feed(pipeline, Data("handshake initiation\n".utf8) + notUTF8 + Data([0x0A]))

        #expect(store.allRecords.map(\.source) == [.wireproxy, .wireproxy])
        #expect(store.allRecords.map(\.text) == [Data("peer(AbCd…WxYz) - Sending handshake initiation".utf8), notUTF8])
        #expect(store.allRecords.allSatisfy { $0.timestamp == clock.wallTime() })
    }

    @Test func aTooLongLineIsSavedAsOneSizeRecordFromWireproxy() {
        let store = FakeLogStore()
        let pipeline = LogPipeline(store: store, state: .available, clock: FakeClock())
        Self.feed(pipeline, Data(repeating: 0x61, count: LineAssembler.limit + 1))
        Self.feed(pipeline, Data("tail\nnext\n".utf8))

        #expect(store.allRecords.map(\.source) == [.wireproxy, .wireproxy])
        #expect(store.allRecords.map(\.text) == [Data(LineAssembler.omittedText.utf8), Data("next".utf8)])
    }

    @Test func theRestWithoutANewlineIsSavedWhenTheOutputEnds() {
        let store = FakeLogStore()
        let pipeline = LogPipeline(store: store, state: .available, clock: FakeClock())
        Self.feed(pipeline, Data("fatal error: unexpected signal".utf8))
        #expect(store.allRecords.isEmpty)

        pipeline.outputEnded()
        #expect(store.allRecords.map(\.text) == [Data("fatal error: unexpected signal".utf8)])
    }

    /// Защитный: ограничивает реализацию конвейера, проходит и до неё.
    @Test func withUnavailableStorageTheOutputIsReadAndDiscarded() {
        // Хранилище, которое приняло бы записи: отбрасывает конвейер, а не оно.
        let store = FakeLogStore()
        let pipeline = LogPipeline(store: store, state: .unavailable, clock: FakeClock())
        Self.feed(pipeline, Data("peer - Sending handshake initiation\nrest".utf8))
        pipeline.outputEnded()
        #expect(store.allRecords.isEmpty)
    }

    // MARK: - Пояснение о невосстановленных учётных данных

    static let explanation =
        "SOCKS5 proxy 127.0.0.1:11080: Proxy credentials could not be recovered. Restart wireproxy to resume connection checks."

    @Test func theExplanationAboutUnrecoveredCredentialsIsRecordedOnce() async throws {
        let h = Harness()
        await h.scheduler.processAdopted([Harness.http, Harness.unrecovered])
        #expect(await h.pending(1))
        #expect(h.logTexts == [Self.explanation])
        #expect(h.log.allRecords.first?.source == .manager)
        h.complete(Harness.httpPort, .success)
        #expect(await h.reaches([.available(at: h.wall(0)), .checkUnavailable]))

        // Периодическая проверка — без нового пояснения. Выход из сна, смена адреса
        // проверки и Check Now — в `CheckUnavailableTests.unrecoveredProxyIsLeftOutOfEveryCheck`.
        h.advance(.seconds(60))
        #expect(await h.pending(1))
        h.complete(Harness.httpPort, .success)
        #expect(await h.settles(pending: 0))
        #expect(h.logTexts == [Self.explanation])

        // После перезапуска учётные данные известны: пояснения нет.
        await h.scheduler.processStopped()
        #expect(await h.startProcess())
        #expect(h.logTexts == [Self.explanation])
    }

    /// Регрессия ревью US3 (замечание 7): Stop восстановленного процесса не
    /// удался, и тот же экземпляр вернулся в `Running` — пояснение не повторяется.
    @Test func aFailedStopOfTheSameInstanceGivesNoSecondExplanation() async {
        let h = Harness()
        let adopted = Harness.status(.running, endpoints: [Harness.http, Harness.unrecovered], origin: .adopted)
        await h.scheduler.supervisorChanged(adopted)
        #expect(await h.pending(1))
        await h.scheduler.supervisorChanged(Harness.status(.stopping, endpoints: [Harness.http, Harness.unrecovered], origin: .adopted))
        await h.scheduler.supervisorChanged(adopted)
        #expect(await h.states == [.checking, .checkUnavailable])
        #expect(h.logTexts == [Self.explanation])
    }

    /// Защитный: пояснение только для восстановленного процесса.
    @Test func aLaunchedProcessGivesNoExplanation() async {
        let h = Harness()
        #expect(await h.startProcess())
        #expect(h.logTexts.isEmpty)
    }

    // MARK: - Медленная запись в лог (ревью US3, замечание 8)

    /// Регрессия: запись о неудачной проверке шла до публикации результата, и
    /// медленный диск задерживал показ состояния соединения.
    @Test func theCheckResultIsPublishedBeforeItsRecordIsWritten() async {
        let h = Harness()
        await h.scheduler.processAdopted([Harness.http])
        #expect(await h.pending(1))
        h.log.holdMessages()
        defer { h.log.releaseMessages() }
        h.complete(Harness.httpPort, Harness.refused)
        #expect(
            await h.eventually(.seconds(1)) {
                h.publications.all.last?.map(\.state) == [.unavailable(reason: .connectionFailed, at: h.wall(0))]
            })
        h.log.releaseMessages()
        #expect(await h.eventually { h.logTexts.count == 1 })
    }

    // MARK: - Недоступное хранилище

    /// Подтверждающий: состояние и причина в меню не зависят от хранилища логов.
    @Test func withUnavailableStorageTheStateAndReasonAreStillShown() async {
        let h = Harness(logStore: UnavailableLogStore())
        await h.scheduler.processAdopted([Harness.http])
        #expect(await h.pending(1))
        h.complete(Harness.httpPort, Harness.refused)
        #expect(await h.reaches([.unavailable(reason: .connectionFailed, at: h.wall(0))]))
        let menu = MenuModel(
            status: Harness.status(.running, endpoints: [Harness.http], origin: .adopted), hasPaths: true,
            connectivity: ConnectivitySnapshot(instance: Harness.marker, proxies: await h.scheduler.proxies))
        #expect(menu.proxyLines.first?.detail?.contains("Connection failed") == true)
        #expect(h.log.allRecords.isEmpty)
    }
}
