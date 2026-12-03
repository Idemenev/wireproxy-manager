import Foundation
import Synchronization
import TestSupport
import WireproxyCore

/// Общий стенд тестов супервизора: подставные порты и журнал порядка вызовов.
final class SupervisorHarness: Sendable {
    static let binary = "/Users/tester/awg-wireproxy/build/wireproxy"
    static let configPath = "/Users/tester/wireproxy/proxy.ini"
    static let user: UInt32 = 501
    static let wireguard = """
        [Interface]
        PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=

        [Peer]
        PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=

        """
    static let config = wireguard + "[http]\nBindAddress = 127.0.0.1:18088\n\n[Socks5]\nBindAddress = 127.0.0.1:11080\n"

    /// Журнал вызовов портов и событий теста: по нему проверяется порядок.
    final class Journal: Sendable {
        private let events = Mutex<[String]>([])
        func add(_ event: String) { events.withLock { $0.append(event) } }
        var all: [String] { events.withLock { $0 } }
        func clear() { events.withLock { $0 = [] } }
    }

    struct RecordingReader: ConfigFileReader {
        let inner: FakeConfigFileReader
        let journal: Journal
        func read(path: String) -> Result<ConfigFileContent, ConfigFileFailure> {
            journal.add("read files")
            return inner.read(path: path)
        }
    }

    struct RecordingPreflight: PreflightRunner {
        let inner: FakePreflightRunner
        let journal: Journal
        func run(_ request: PreflightRequest, isCancelled: @Sendable () -> Bool) -> PreflightResult {
            journal.add("preflight")
            return inner.run(request, isCancelled: isCancelled)
        }
        func cancel() {
            journal.add("cancel preflight")
            inner.cancel()
        }
    }

    struct RecordingProbe: AddressProbe {
        let inner: FakeAddressProbe
        let journal: Journal
        func occupied(among addresses: [ListenAddress]) -> [ListenAddress] {
            journal.add("check addresses")
            return inner.occupied(among: addresses)
        }
    }

    /// Запуск «процесса»: после него источник сведений отвечает за этот PID как за свой процесс.
    struct ConfiguringLauncher: ProcessLauncher {
        let inner: FakeProcessLauncher
        let inspector: FakeProcessInspector
        let journal: Journal
        /// Запущенный процесс не удаётся проверить: список процессов недоступен.
        let unverifiable: Bool
        /// Пауза перед запуском процесса.
        let pause: Pause

        func launch(
            _ request: ProcessLaunchRequest, output: any OutputConsumer,
            onTermination: @escaping @Sendable (ProcessTermination) -> Void
        ) throws(ProcessLaunchFailure) -> LaunchedProcess {
            journal.add("launch")
            pause.hit()
            let launched = try inner.launch(request, output: output, onTermination: onTermination)
            let pid = launched.pid
            inspector.setTokens([.success(SupervisorHarness.token(pid))], forPID: pid)
            inspector.setTraits(
                [
                    .success(
                        ProcessTraits(
                            environment: request.environment, executablePath: request.executablePath,
                            userID: SupervisorHarness.user,
                            startTime: ProcessStartTime(seconds: 1_796_040_000 + Int64(pid), microseconds: 0)))
                ], forPID: pid)
            inspector.setCandidates(unverifiable ? .failure(.unavailable(systemErrorCode: nil)) : .success([pid]))
            return launched
        }
    }

    /// Опубликованные супервизором состояния.
    final class StatusLog: Sendable {
        private let values = Mutex<[SupervisorStatus]>([])
        func add(_ status: SupervisorStatus) { values.withLock { $0.append(status) } }
        var all: [SupervisorStatus] { values.withLock { $0 } }
    }

    /// Маркеры экземпляров по порядку: предсказуемые значения для тестов.
    final class MarkerSource: Sendable {
        private let count = Mutex(0)
        var used: Int { count.withLock { $0 } }
        func next() -> String {
            let number = count.withLock { value -> Int in
                value += 1
                return value
            }
            return String(format: "6F1B2C3D-0000-4000-8000-%012d", number)
        }
    }

    static func token(_ pid: Int32) -> ProcessToken {
        ProcessToken(pid: pid, pidVersion: 700_000 + pid, words: [0, 501, 20, 501, 20, UInt32(pid), 0, UInt32(700_000 + pid)])
    }

    let journal = Journal()
    let reader = FakeConfigFileReader()
    let preflight = FakePreflightRunner()
    let probe = FakeAddressProbe()
    let store = FakeInstanceRecordStore()
    let launcher = FakeProcessLauncher()
    let inspector = FakeProcessInspector()
    let sender = FakeSignalSender()
    let log = FakeLogStore()
    let clock = FakeClock()
    let settings = FakeSettingsStore([.binaryPath: SupervisorHarness.binary, .configPath: SupervisorHarness.configPath])
    let exitWatcher = FakeProcessExitWatcher()
    let statuses = StatusLog()
    /// Пауза перед запуском процесса: взводится тестом.
    let launchPause = Pause()
    let markers = MarkerSource()
    /// Паузы между повторами проверки принадлежности при восстановлении.
    let recoveryPauses = MarkerSource()
    let supervisor: Supervisor

    /// `queuedLog` — записи приложения через очередь, как в приложении (`QueuedLogStore`).
    init(config: String = SupervisorHarness.config, unverifiableLaunch: Bool = false, queuedLog: Bool = false) {
        reader.setFile(config, at: SupervisorHarness.configPath)
        let journal = journal
        let reader = reader
        let preflight = preflight
        let probe = probe
        let store = store
        let launcher = launcher
        let inspector = inspector
        let log: any LogStore = queuedLog ? QueuedLogStore(log) : log
        let clock = clock
        let statuses = statuses
        let markers = markers
        let recoveryPauses = recoveryPauses
        let exitWatcher = exitWatcher
        let launchPause = launchPause
        supervisor = Supervisor(
            makeSequence: { marker in
                LaunchSequence(
                    preparation: ConfigPreparation(reader: RecordingReader(inner: reader, journal: journal)) { [:] },
                    preflight: RecordingPreflight(inner: preflight, journal: journal),
                    addressProbe: RecordingProbe(inner: probe, journal: journal), recordStore: store,
                    launcher: ConfiguringLauncher(
                        inner: launcher, inspector: inspector, journal: journal, unverifiable: unverifiableLaunch, pause: launchPause),
                    inspector: inspector, logStore: log, clock: clock, currentUserID: SupervisorHarness.user,
                    workingDirectory: "/Users/tester", canonicalPath: { $0 }, makeMarker: { marker })
            },
            settings: settings, sender: sender, inspector: inspector,
            preflight: RecordingPreflight(inner: preflight, journal: journal), recordStore: store, logStore: log, clock: clock,
            recovery: Recovery(
                recordStore: store, inspector: inspector, exitWatcher: exitWatcher, currentUserID: SupervisorHarness.user,
                pause: { _ = recoveryPauses.next() }),
            makeMarker: { markers.next() },
            makeOutput: { FakeOutputConsumer() },
            onChange: { status in statuses.add(status) })
        // Сигналы записываются в общий журнал.
        sender.onSend { [journal] sent in journal.add("signal \(sent.signal)") }
    }

    /// PID процесса, запущенного n-м по счёту.
    func pid(_ number: Int) -> Int32 { 5000 + Int32(number) }

    /// «Процесс» завершается по `SIGINT` с этим кодом, как корректно останавливающаяся сборка.
    func exitOnInterrupt(code: Int32 = 0) {
        sender.onSend { [journal, launcher] sent in
            journal.add("signal \(sent.signal)")
            if sent.signal == .interrupt {
                journal.add("terminated")
                launcher.terminate(pid: sent.token.pid, with: .exited(code: code))
            }
        }
    }

    /// «Процесс» не реагирует на `SIGINT` и завершается только от `SIGKILL`.
    func exitOnKillOnly() {
        sender.onSend { [journal, launcher] sent in
            journal.add("signal \(sent.signal)")
            if sent.signal == .kill {
                journal.add("terminated")
                launcher.terminate(pid: sent.token.pid, with: .signaled(signal: 9))
            }
        }
    }

    var status: SupervisorStatus {
        get async { await supervisor.status }
    }

    /// Надписи состояний в порядке публикации, без повторов подряд.
    var publishedLabels: [String] {
        statuses.all.map(\.process.label).reduce(into: [String]()) { labels, label in
            if labels.last != label { labels.append(label) }
        }
    }

    var logTexts: [String] { log.allRecords.map { String(decoding: $0.text, as: UTF8.self) } }

    /// Ждёт, пока условие не выполнится; супервизор обрабатывает события асинхронно.
    func eventually(_ timeout: Duration = .seconds(3), _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return await condition()
    }

    /// Ждёт состояния процесса.
    func reaches(_ state: ProcessState) async -> Bool {
        await eventually { await self.supervisor.status.process == state }
    }
}
