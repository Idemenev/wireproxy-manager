import Darwin
import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Хранение логов (SC-025; сценарии 17, 21, 22, 28, 32, 33 истории 3):
/// расположение вне репозитория, отказ хранилища при доступных служебных
/// файлах, восстановление управления. Только временные каталоги и loopback.
@Suite struct LogStorageAcceptanceTests {
    typealias Probe = LogSecretsAcceptanceTests.RefusingProbe

    static func mode(_ url: URL) -> mode_t {
        var status = stat()
        return lstat(url.path, &status) == 0 ? status.st_mode & 0o7777 : 0
    }

    static func texts(_ records: [StoredLogRecord], _ source: LogSource) -> [String] {
        records.filter { $0.source == source }.map { String(decoding: $0.text, as: UTF8.self) }
    }

    // MARK: - Расположение (сценарий 28)

    @Test func theWorkingTreeOfTheRepositoryHasNoSavedLogs() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path))
        let skipped: Set<String> = [".build", ".git", ".swiftpm"]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        var found: [String] = []
        for case let url as URL in walker {
            if skipped.contains(url.lastPathComponent) {
                walker.skipDescendants()
                continue
            }
            if StorageProtectionName.isSegment(url.lastPathComponent) { found.append(url.path) }
        }
        #expect(found.isEmpty, "\(found)")
    }

    // MARK: - Отказ хранилища (сценарий 33, SC-025)

    @Test(.timeLimit(.minutes(1))) func withAnUnsecuredStorageTheProcessAndChecksWorkWithoutLogs() async throws {
        let origin = try LoopbackOrigin()
        let scheduler = Mutex<CheckScheduler?>(nil)
        let segment = Data(#"{"t":"2026-12-03T12:00:00.000Z","s":"wireproxy","m":"artificial earlier record"}"#.utf8 + [0x0A])
        let locked = Mutex<URL?>(nil)
        // Каталог `Logs/` с открытыми правами и флагом неизменяемости: исправить права система не даёт.
        let stand = try AcceptanceStand(
            onStatus: { status in _ = scheduler.withLock { $0 }?.supervisorStatusPublished(status) },
            logs: .init(prepare: { logs in
                try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
                try segment.write(to: logs.appendingPathComponent("log-1.jsonl"))
                guard chflags(logs.path, UInt32(UF_IMMUTABLE)) == 0 else { throw CocoaError(.fileWriteNoPermission) }
                locked.withLock { $0 = logs }
            }))
        defer {
            if let logs = locked.withLock({ $0 }) { chflags(logs.path, 0) }
            stand.cleanUp()
        }
        let store = try #require(stand.logs)
        #expect(store.state == .unavailable)
        try stand.fake.writeControl(#"{"run": {"httpProxy": "127.0.0.1:\#(stand.port)", "stderrLines": ["output while logs are unavailable"]}}"#)
        let published = Mutex<[ConnectivitySnapshot]>([])
        let checks = CheckScheduler(
            probe: Probe(), clock: SystemClock(), logStore: store, checkURL: Settings.defaultCheckURL,
            onChange: { snapshot in published.withLock { $0.append(snapshot) } })
        scheduler.withLock { $0 = checks }

        // Окно логов: только сообщение о хранилище, записей нет.
        let window = LogWindowModel(storage: store.state, records: store.latestRecords(limit: 500), status: await stand.status)
        #expect(window.statusLine == "Logs unavailable: log storage could not be secured.")
        #expect(window.records.isEmpty)

        // Запуск: запись экземпляра сохранена; запрос через прокси заглушки проходит
        // (прокси заглушки начинает слушать вскоре после запуска процесса).
        #expect(await stand.supervisor.start() == .accepted)
        #expect(await stand.status.process == .running)
        #expect(FileManager.default.fileExists(atPath: stand.recordURL.path))
        #expect(await stand.eventually { origin.getThroughProxy(port: stand.port).hasPrefix("HTTP/1.1 204") })

        // Check Now при контролируемой неудаче: состояние и причина — в меню.
        #expect(await stand.eventually(.seconds(15)) { await checks.checkNow() == .accepted })
        #expect(
            await stand.eventually {
                published.withLock { $0.last?.proxies.first.map { if case .unavailable = $0.state { true } else { false } } ?? false }
            })
        let snapshot = try #require(published.withLock { $0.last })
        let menu = MenuModel(status: await stand.status, hasPaths: true, connectivity: snapshot)
        #expect(menu.proxyLines.first?.detail == "Connection failed")

        // Перезапуск и остановка работают.
        #expect(await stand.supervisor.restart() == .accepted)
        #expect(await stand.status.process == .running)
        #expect(await stand.eventually { origin.getThroughProxy(port: stand.port).hasPrefix("HTTP/1.1 204") })
        #expect(await stand.supervisor.stop() == .accepted)
        #expect(await stand.status.process == .stopped)

        // В хранилище ничего не записано: прежний сегмент не изменён, новых файлов нет.
        let logs = stand.directory.logsURL
        #expect(try FileManager.default.contentsOfDirectory(atPath: logs.path) == ["log-1.jsonl"])
        #expect(try Data(contentsOf: logs.appendingPathComponent("log-1.jsonl")) == segment)
        #expect(store.latestRecords(limit: 500).isEmpty)
    }

    // MARK: - Восстановление управления (сценарии 21, 22, 17)

    /// Хранилище «упавшего» приложения: в тесте его объекты ещё живы, но после
    /// «сбоя» ничего не пишут — ни вывод, ни собственные записи.
    final class CrashableStore: LogStore {
        let inner: any LogStore
        let crashed = Mutex(false)
        init(_ inner: any LogStore) { self.inner = inner }
        var isAlive: Bool { !crashed.withLock { $0 } }
        func appendOutputLine(_ line: Data, receivedAt: Date) { if isAlive { inner.appendOutputLine(line, receivedAt: receivedAt) } }
        func appendMessage(_ message: DiagnosticMessage, createdAt: Date) { if isAlive { inner.appendMessage(message, createdAt: createdAt) } }
        func latestRecords(limit: Int) -> [StoredLogRecord] { inner.latestRecords(limit: limit) }
    }

    @Test(.timeLimit(.minutes(1))) func afterAdoptionEarlierRecordsStayAndNewOutputReturnsAfterRestart() async throws {
        let crashable = Mutex<CrashableStore?>(nil)
        let stand = try AcceptanceStand(
            logs: .init(wrapStore: { store in
                let wrapped = CrashableStore(store)
                crashable.withLock { $0 = wrapped }
                return wrapped
            }))
        defer { stand.cleanUp() }
        let store = try #require(stand.logs)
        try stand.fake.writeControl(
            #"{"run": {"writes": [{"text": "first instance\n", "pauseMilliseconds": 1500}, {"text": "after adoption\n"}]}}"#)

        #expect(await stand.supervisor.start() == .accepted)
        #expect(await stand.eventually { Self.texts(store.latestRecords(limit: 50), .wireproxy).contains("first instance") })
        let pid = try #require(await stand.status.managed?.token?.pid)

        // Приложение «упало» и запущено снова: новый супервизор берёт процесс под управление.
        try #require(crashable.withLock { $0 }).crashed.withLock { $0 = true }
        // Хранилище нового запуска приложения: одно на запуск, его же читает окно.
        let reopened = SegmentedLogStore(logs: stand.directory.logsURL)
        let relaunched = stand.relaunchedSupervisor(logs: reopened)
        await relaunched.recover()
        #expect(await relaunched.status.process == .running)
        #expect(await relaunched.status.managed?.output == .unavailableUntilRestart)

        // Окно нового запуска: прежние записи видны, строка FR-070 показана.
        var window = LogWindowModel(storage: reopened.state, records: reopened.latestRecords(limit: 500), status: await relaunched.status)
        #expect(window.statusLine == "Wireproxy logs unavailable until process restart.")
        #expect(Self.texts(window.records, .wireproxy).contains("first instance"))
        // Процесс пишет дальше, но новых записей wireproxy нет.
        #expect(stand.fake.waitForWrites() != nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!Self.texts(reopened.latestRecords(limit: 500), .wireproxy).contains("after adoption"))

        // Restart пользователем: записи нового экземпляра снова сохраняются, строки FR-070 нет.
        try stand.fake.writeControl(#"{"run": {"stderrLines": ["second instance"]}}"#)
        #expect(await relaunched.restart() == .accepted)
        #expect(await relaunched.status.process == .running)
        #expect(await relaunched.status.managed?.token?.pid != pid)
        #expect(await stand.eventually { Self.texts(reopened.latestRecords(limit: 50), .wireproxy).contains("second instance") })
        window.update(await relaunched.status)
        #expect(window.statusLine == nil)

        // Права хранилища: каталог 0700, сегменты 0600 (сценарий 17).
        let logs = stand.directory.logsURL
        #expect(Self.mode(logs) == 0o700)
        for name in try FileManager.default.contentsOfDirectory(atPath: logs.path) {
            #expect(Self.mode(logs.appendingPathComponent(name)) == 0o600, "\(name)")
        }
        _ = await relaunched.stop()
    }
}

/// Имя сегмента хранилища логов: `log-<номер>.jsonl` (contracts/storage.md).
enum StorageProtectionName {
    static func isSegment(_ name: String) -> Bool {
        name.wholeMatch(of: /log-[0-9]+\.jsonl/) != nil
    }
}
