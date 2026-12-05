import Foundation
import Synchronization
import TestSupport
import WireproxyCore
import WireproxySystem

/// Стенд приёмочных тестов: супервизор из системных адаптеров, заглушка
/// `FakeWireproxy`, временный каталог приложения и искусственная конфигурация.
final class AcceptanceStand: Sendable {
    static let wireguard = """
        [Interface]
        PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=
        Address = 10.200.0.2/32

        [Peer]
        PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=
        Endpoint = 127.0.0.1:51820

        """

    struct NoFreePort: Error {}

    /// Опубликованные состояния с временем публикации по монотонным часам.
    final class StatusLog: Sendable {
        private let values = Mutex<[(time: ContinuousClock.Instant, status: SupervisorStatus)]>([])
        func add(_ status: SupervisorStatus) { values.withLock { $0.append((ContinuousClock.now, status)) } }
        var all: [SupervisorStatus] { values.withLock { $0.map(\.status) } }
        /// Когда впервые опубликовано это состояние процесса.
        func time(of state: ProcessState) -> ContinuousClock.Instant? {
            values.withLock { $0.first { $0.status.process == state }?.time }
        }
    }

    let fake: FakeWireproxyInstallation
    let temporary: TemporaryDirectory
    let directory: AppDirectory
    let settings = FakeSettingsStore()
    let log = FakeLogStore()
    /// Настоящее хранилище логов в каталоге приложения стенда, если стенд собран с логами.
    let logs: SegmentedLogStore?
    let statuses = StatusLog()
    private let makeOutput: @Sendable () -> any OutputConsumer

    /// Стенд с настоящими логами, как в приложении: хранилище в `Logs/` каталога
    /// приложения стенда и сборщик строк на каждый запущенный процесс.
    struct Logs: Sendable {
        /// Вызывается с путём `Logs/` до создания хранилища.
        var prepare: @Sendable (URL) throws -> Void = { _ in }
        /// Обёртка потребителя вывода каждого запуска: так тест приостанавливает чтение.
        var wrapOutput: @Sendable (any OutputConsumer) -> any OutputConsumer = { $0 }
        /// Обёртка хранилища для супервизора и конвейера: так тест «роняет» приложение.
        var wrapStore: @Sendable (SegmentedLogStore) -> any LogStore = { $0 }
    }
    let supervisor: Supervisor
    let configURL: URL
    let port: UInt16

    /// `onStatus` получает каждое опубликованное состояние, в порядке публикации.
    init(
        services: String? = nil, preflightLimit: TimeInterval = SystemPreflightRunner.timeLimit,
        onStatus: @escaping @Sendable (SupervisorStatus) -> Void = { _ in }, logs: Logs? = nil
    ) throws {
        fake = try FakeWireproxyInstallation()
        temporary = try TemporaryDirectory(prefix: "wpm-acceptance")
        directory = AppDirectory(url: temporary.url.appendingPathComponent("app", isDirectory: true))
        try directory.prepare()
        let supervisorLog: any LogStore
        if let logs {
            try logs.prepare(directory.logsURL)
            let store = SegmentedLogStore(logs: directory.logsURL)
            self.logs = store
            let wrapped = logs.wrapStore(store)
            supervisorLog = wrapped
            makeOutput = { logs.wrapOutput(LogPipeline(store: wrapped, state: store.state, clock: SystemClock())) }
        } else {
            self.logs = nil
            supervisorLog = log
            makeOutput = { DiscardingOutputConsumer() }
        }
        port = try Self.freePort()
        configURL = temporary.url.appendingPathComponent("proxy.ini")
        try Self.write(Self.wireguard + (services ?? "[http]\nBindAddress = 127.0.0.1:\(port)\n"), to: configURL)
        settings.set(fake.executableURL.path, for: .binaryPath)
        settings.set(configURL.path, for: .configPath)
        let statuses = statuses
        supervisor = SystemSupervisor.make(
            directory: directory, settings: settings, logStore: supervisorLog, preflight: SystemPreflightRunner(timeLimit: preflightLimit),
            makeOutput: makeOutput,
            onChange: {
                statuses.add($0)
                onStatus($0)
            })
    }

    /// Хранилище логов супервизора: настоящее либо подставное `log`.
    var logStore: any LogStore { logs ?? log }

    /// Ещё один супервизор над тем же каталогом приложения: приложение после
    /// перезапуска. С настоящими логами — с хранилищем `store` над тем же `Logs/`,
    /// как у нового запуска приложения (одно на запуск).
    func relaunchedSupervisor(logs store: SegmentedLogStore? = nil) -> Supervisor {
        guard let store else { return SystemSupervisor.make(directory: directory, settings: settings, logStore: log) }
        return SystemSupervisor.make(
            directory: directory, settings: settings, logStore: store,
            makeOutput: { LogPipeline(store: store, state: store.state, clock: SystemClock()) })
    }

    /// Файл с режимом 0600, как требует приложение.
    static func write(_ text: String, to url: URL, mode: Int = 0o600) throws {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// Свободный порт loopback для прокси заглушки.
    static func freePort() throws -> UInt16 {
        guard let port = LoopbackPort.free() else { throw NoFreePort() }
        return port
    }

    var status: SupervisorStatus {
        get async { await supervisor.status }
    }

    var recordURL: URL { directory.instanceRecordURL }
    var logTexts: [String] { log.allRecords.map { String(decoding: $0.text, as: UTF8.self) } }

    /// PID процессов заглушки в рабочем режиме, по журналу.
    func runPIDs() throws -> [Int32] { try fake.journal().filter { $0.mode == "run" }.map(\.pid) }

    /// Завершает все процессы заглушки, оставшиеся после теста: по пути её
    /// копии и audit token, без сигнала по PID из журнала.
    func cleanUp() {
        TestProcessSignals.system.terminateAll(startedFrom: fake.canonicalExecutablePath)
    }

    func eventually(_ timeout: Duration = .seconds(5), _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    func reaches(_ state: ProcessState, in timeout: Duration = .seconds(5)) async -> Bool {
        await eventually(timeout) { await self.supervisor.status.process == state }
    }

    /// Текст сообщения текущей ошибки операции.
    func noticeText() async -> String? {
        await supervisor.status.notice.map { MessageCatalogue.text(for: $0.message) }
    }
}
