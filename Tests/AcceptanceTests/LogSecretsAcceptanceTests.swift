import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Секреты и логи (TR-005, SC-010; сценарии 26, 27, 30 истории 3) на
/// настоящем хранилище логов во временном каталоге. Секреты — только
/// искусственные. Приложение секреты не распознаёт и не фильтрует: запись
/// wireproxy хранится и показывается как получена, а в собственных записях и
/// сообщениях приложения секретов нет потому, что они составлены по каталогу.
@Suite struct LogSecretsAcceptanceTests {
    typealias Secrets = LaunchSecretsAcceptanceTests

    /// Проба, которая начинает соединение и получает отказ с кодом системной ошибки.
    struct RefusingProbe: ConnectivityProbe {
        func check(_ request: ProbeRequest, permit: CheckPermit) async -> ProbeOutcome {
            guard permit.admit({ _ in }) else { return .failure(reason: .connectionFailed, systemErrorCode: nil) }
            return .failure(reason: .connectionFailed, systemErrorCode: ECONNREFUSED)
        }
    }

    /// Байты всех сегментов хранилища — так, как они лежат на диске.
    static func segmentBytes(_ stand: AcceptanceStand) throws -> Data {
        let names = try FileManager.default.contentsOfDirectory(atPath: stand.directory.logsURL.path).sorted()
        return try names.reduce(into: Data()) { $0 += try Data(contentsOf: stand.directory.logsURL.appendingPathComponent($1)) }
    }

    @Test func aWireproxyRecordWithSecretsIsSavedAndShownUnchanged() async throws {
        let stand = try AcceptanceStand(logs: .init())
        defer { stand.cleanUp() }
        let store = try #require(stand.logs)
        try AcceptanceStand.write(AcceptanceStand.wireguard + Secrets.services(stand.port), to: stand.configURL)
        // Запись с ключом и паролем, с кавычками и обратной косой чертой; в пределах 10 900 байт (contracts/storage.md).
        let line = #"peer handshake key=\#(Secrets.privateKey) password="\#(Secrets.password)" user=\#(Secrets.user) path=C:\tmp"#
            + String(repeating: "x", count: 10_000)
        let control: [String: Any] = ["run": ["stderrLines": [line]]]
        try stand.fake.writeControl(String(decoding: try JSONSerialization.data(withJSONObject: control), as: UTF8.self))

        #expect(await stand.supervisor.start() == .accepted)
        #expect(await stand.eventually { store.latestRecords(limit: 10).contains { $0.source == .wireproxy } })

        let record = try #require(store.latestRecords(limit: 10).first { $0.source == .wireproxy })
        #expect(record.text == Data(line.utf8))
        // Окно показывает её как есть: значения не замаскированы, запись не заменена.
        let window = LogWindowModel(storage: store.state, records: store.latestRecords(limit: 500), status: await stand.status)
        let shown = try #require(window.records.last { $0.source == .wireproxy })
        #expect(LogWindowModel.line(shown).hasSuffix("  wireproxy  " + line))
        _ = await stand.supervisor.stop()
    }

    @Test func recordsAndMessagesOfTheApplicationHaveNoSecretsNorSystemErrorText() async throws {
        let scheduler = Mutex<CheckScheduler?>(nil)
        let stand = try AcceptanceStand(
            onStatus: { status in _ = scheduler.withLock { $0 }?.supervisorStatusPublished(status) }, logs: .init())
        defer { stand.cleanUp() }
        let store = try #require(stand.logs)
        try AcceptanceStand.write(AcceptanceStand.wireguard + Secrets.services(stand.port), to: stand.configURL)
        let published = Mutex<[ConnectivitySnapshot]>([])
        let checks = CheckScheduler(
            probe: RefusingProbe(), clock: SystemClock(), logStore: store, checkURL: Settings.defaultCheckURL,
            onChange: { snapshot in published.withLock { $0.append(snapshot) } })
        scheduler.withLock { $0 = checks }
        var notices: [String] = []

        // Запуск, неудачная проверка соединения через прокси с учётными данными, остановка.
        #expect(await stand.supervisor.start() == .accepted)
        #expect(await stand.eventually { store.latestRecords(limit: 50).contains { String(decoding: $0.text, as: UTF8.self).hasPrefix("HTTP proxy") } })
        let failed = try #require(published.withLock { $0.last { !$0.proxies.isEmpty } })
        let menu = MenuModel(status: await stand.status, hasPaths: true, connectivity: failed)
        _ = await stand.supervisor.stop()
        // Отказ проверки конфигурации: значение в кавычках.
        try AcceptanceStand.write(AcceptanceStand.wireguard + Secrets.services(stand.port, password: "\"\(Secrets.password)\""), to: stand.configURL)
        _ = await stand.supervisor.start()
        notices += [await stand.noticeText()].compactMap { $0 }
        // Ошибка запуска: исполняемого файла нет; текст системной ошибки в сообщение не входит.
        try AcceptanceStand.write(AcceptanceStand.wireguard + Secrets.services(stand.port), to: stand.configURL)
        stand.settings.set(stand.temporary.url.appendingPathComponent("missing-wireproxy").path, for: .binaryPath)
        _ = await stand.supervisor.start()
        notices += [await stand.noticeText()].compactMap { $0 }
        try #require(notices.count == 2)

        let manager = store.latestRecords(limit: 500).filter { $0.source == .manager }.map { String(decoding: $0.text, as: UTF8.self) }
        #expect(manager.contains("Configuration validated"))
        #expect(manager.contains { $0.hasPrefix("HTTP proxy 127.0.0.1:\(stand.port): Connection failed.") && $0.hasSuffix("Error: POSIX 61.") })
        let interface = notices + menu.proxyLines.flatMap { [$0.text, $0.detail ?? ""] } + [menu.statusLine]
        let disk = String(decoding: try Self.segmentBytes(stand), as: UTF8.self)
        // Значений секретов нет ни в записях приложения на диске, ни в сообщениях интерфейса.
        for secret in Secrets.secrets {
            #expect(!disk.contains(secret))
            #expect(interface.allSatisfy { !$0.contains(secret) })
        }
        // Текста системных ошибок нет: только категория и код.
        for code in [ECONNREFUSED, ENOENT] {
            let systemText = String(cString: strerror(code))
            #expect(!disk.contains(systemText), "\(systemText)")
            #expect(interface.allSatisfy { !$0.contains(systemText) }, "\(systemText)")
        }
    }
}
