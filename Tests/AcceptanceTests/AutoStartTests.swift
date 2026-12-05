import AppKit
import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxyManagerApp
import WireproxySystem

/// Автоматический запуск при запуске Manager (003, TR-001, research.md R-4).
/// Композиция собрана так же, как в приложении, во временном каталоге стенда
/// и с подставным хранилищем настроек. Команды Start тест не вызывает: запуск
/// выполняет сама сборка.
@MainActor
@Suite(.serialized) struct AutoStartTests {
    typealias Inventory = StateInventoryTests
    typealias Stand = AcceptanceStand

    /// Собранное приложение: делегат держит композицию до конца теста.
    struct Assembled {
        let delegate: AppDelegate
        let composition: Composition
        let supervisor: Supervisor
        /// Команда Start, поставленная сборкой: итог проверяется после её конца.
        let startup: Task<CommandResult, Never>
    }

    static func assemble(_ stand: Stand) throws -> Assembled {
        let delegate = AppDelegate()
        let composition: Composition = try #require(Inventory.stored("composition", of: delegate))
        // Адрес проверки — имя, которое не разрешается нигде: наружу запросов нет.
        stand.settings.set("https://check.wpm-test.invalid/generate_204", for: .checkURL)
        composition.assemble(directory: stand.directory, store: stand.settings)
        let supervisor: Supervisor = try #require(Inventory.stored("supervisor", of: composition))
        let startup: Task<CommandResult, Never> = try #require(Inventory.stored("startup", of: composition))
        return Assembled(delegate: delegate, composition: composition, supervisor: supervisor, startup: startup)
    }

    @Test func pathsAreSetAndNoPreviousProcessSoTheProxyStartsOnce() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }

        let app = try Self.assemble(stand)

        #expect(await app.startup.value == .accepted)
        #expect(await app.supervisor.status.process == .running)
        #expect(await app.supervisor.status.notice == nil)
        // Один запуск тем же способом, что Start: одна проверка конфигурации и один процесс.
        // Запись о запуске заглушка делает чуть позже, чем приложение подтверждает запуск.
        #expect(try stand.fake.waitForJournal(count: 2).map(\.mode) == ["check", "run"])
        #expect(try stand.runPIDs().count == 1)
        // Меню показывает то же состояние, что после ручного Start.
        #expect(await stand.eventually { await MainActor.run { Inventory.stored("status", of: app.composition, as: SupervisorStatus.self)?.process == .running } })

        #expect(await app.supervisor.stop() == .accepted)
    }

    @Test func pathsAreNotSetSoNothingStartsAndNoMessageAppears() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        stand.settings.set(nil, for: .binaryPath)
        stand.settings.set(nil, for: .configPath)

        let app = try Self.assemble(stand)

        #expect(await app.startup.value == .rejected)
        #expect(await app.supervisor.status.process == .stopped)
        #expect(await app.supervisor.status.notice == nil)
        #expect(try stand.fake.journal().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: stand.recordURL.path))
    }

    @Test func failedStartIsShownLikeAManualStartAndIsNotRepeated() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        // Проверка конфигурации wireproxy отклоняет её — тот же исход, что у ручного Start.
        let control: [String: Any] = ["check": ["output": "configuration error\n", "exitCode": 1]]
        try stand.fake.writeControl(String(decoding: try JSONSerialization.data(withJSONObject: control), as: UTF8.self))

        let app = try Self.assemble(stand)

        #expect(await app.startup.value == .accepted)
        #expect(await app.supervisor.status.process == .stopped)
        let notice = try #require(await app.supervisor.status.notice)
        #expect(MessageCatalogue.text(for: notice.message) == "Configuration rejected by wireproxy. File: \(stand.configURL.path). Exit code: 1.")
        // Одна попытка: после конца команды ровно одна проверка конфигурации и
        // ни одного процесса; в логе приложения — одно сообщение об отказе
        // (запись идёт через очередь записи лога и доставляется позже).
        let logStore: SegmentedLogStore = try #require(Inventory.stored("logStore", of: app.composition))
        @Sendable func refusals() -> Int {
            logStore.latestRecords(limit: 500).filter { String(decoding: $0.text, as: UTF8.self).hasPrefix("Configuration rejected by wireproxy.") }.count
        }
        #expect(await stand.eventually { refusals() == 1 })
        #expect(try stand.fake.journal().map(\.mode) == ["check"])
        // Повтора нет: новых сообщений не появилось, сообщение об ошибке осталось.
        #expect(refusals() == 1)
        #expect(await app.supervisor.status.notice == notice)
        #expect(!FileManager.default.fileExists(atPath: stand.recordURL.path))
    }
}
