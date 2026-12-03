import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore

/// Последовательность запуска (contracts/process-launch.md, R-03, R-06, R-08)
/// с подставными портами. Ключи, имена и пароли искусственные.
@Suite struct LaunchSequenceTests {
    static let binary = "/Users/tester/awg-wireproxy/build/wireproxy"
    /// Канонический путь исполняемого файла: таким его сообщает система.
    static let executable = "/System/Volumes/Data/Users/tester/awg-wireproxy/build/wireproxy"
    static let configPath = "/Users/tester/wireproxy/proxy.ini"
    static let home = "/Users/tester"
    static let marker = "6F1B2C3D-0000-4000-8000-00000000F001"
    static let user: UInt32 = 501
    static let pid: Int32 = 5001
    static let startTime = ProcessStartTime(seconds: 1_796_040_001, microseconds: 250_000)
    static let token = ProcessToken(pid: pid, pidVersion: 777, words: [0, 501, 20, 501, 20, UInt32(pid), 0, 777])

    static let wireguard = """
        [Interface]
        PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=

        [Peer]
        PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=

        """
    static let config =
        wireguard + """
            [http]
            BindAddress = 127.0.0.1:18088
            Username = wpm-test-http-user
            Password = $WPM_FIXTURE_PASSWORD

            [Socks5]
            BindAddress = [::1]:11080

            [UDPProxyTunnel]
            BindAddress = 127.0.0.1:15353
            Target = 10.200.0.1:53

            """
    static let serviceVariables = [
        "WIREPROXY_MANAGER_HTTP_USERNAME_1": "wpm-test-http-user", "WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-password-1",
    ]

    /// Общий журнал вызовов портов: по нему проверяется порядок шагов.
    final class Journal: Sendable {
        private let events = Mutex<[String]>([])
        func add(_ event: String) { events.withLock { $0.append(event) } }
        var all: [String] { events.withLock { $0 } }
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

        func cancel() { inner.cancel() }
    }

    struct RecordingProbe: AddressProbe {
        let inner: FakeAddressProbe
        let journal: Journal
        func occupied(among addresses: [ListenAddress]) -> [ListenAddress] {
            journal.add("check addresses")
            return inner.occupied(among: addresses)
        }
    }

    final class RecordingStore: InstanceRecordStore {
        let inner: FakeInstanceRecordStore
        let journal: Journal
        /// Номер сохранения, которое завершится ошибкой; 0 — ни одно.
        let failingSave: Int
        private let saves = Mutex(0)

        init(inner: FakeInstanceRecordStore, journal: Journal, failingSave: Int) {
            self.inner = inner
            self.journal = journal
            self.failingSave = failingSave
        }

        func read() -> InstanceRecordReadResult { inner.read() }

        func save(_ record: InstanceRecord) throws(InstanceRecordStoreFailure) {
            journal.add("save record \(record.state)")
            let number = saves.withLock { value -> Int in
                value += 1
                return value
            }
            if number == failingSave { throw InstanceRecordStoreFailure(systemErrorCode: EIO) }
            try inner.save(record)
        }

        func remove() throws(InstanceRecordStoreFailure) {
            journal.add("remove record")
            try inner.remove()
        }
    }

    struct RecordingLauncher: ProcessLauncher {
        let inner: FakeProcessLauncher
        let journal: Journal
        func launch(
            _ request: ProcessLaunchRequest, output: any OutputConsumer,
            onTermination: @escaping @Sendable (ProcessTermination) -> Void
        ) throws(ProcessLaunchFailure) -> LaunchedProcess {
            journal.add("launch")
            return try inner.launch(request, output: output, onTermination: onTermination)
        }
    }

    struct RecordingInspector: ProcessInspector {
        let inner: FakeProcessInspector
        let journal: Journal
        /// Вызывается при чтении признаков процесса: тест завершает им «процесс» посреди шага 8.
        var onTraits: (@Sendable () -> Void)?
        func token(forPID pid: Int32) -> Result<ProcessToken, ProcessLookupFailure> {
            journal.add("token")
            return inner.token(forPID: pid)
        }
        func traits(forPID pid: Int32) -> Result<ProcessTraits, ProcessLookupFailure> {
            journal.add("traits")
            onTraits?()
            return inner.traits(forPID: pid)
        }
        func processIDs(executablePath: String) -> Result<[Int32], ProcessLookupFailure> {
            journal.add("find by marker")
            return inner.processIDs(executablePath: executablePath)
        }
        func bootSessionUUID() -> String? { inner.bootSessionUUID() }
    }

    /// Подставные порты одного запуска.
    final class Setup: Sendable {
        let journal = Journal()
        let reader = FakeConfigFileReader()
        let preflight = FakePreflightRunner()
        let probe = FakeAddressProbe()
        let store = FakeInstanceRecordStore()
        let launcher = FakeProcessLauncher()
        let inspector = FakeProcessInspector()
        let log = FakeLogStore()
        let clock = FakeClock()
        let output = FakeOutputConsumer()
        let environmentCalls = Mutex(0)
        let pauses = Mutex(0)
        let terminations = Mutex<[ProcessTermination]>([])
        let failingSave: Int
        /// Процесс завершается сам, пока идёт подтверждение принадлежности.
        let exitsDuringConfirmation: Bool

        init(config: String = LaunchSequenceTests.config, failingSave: Int = 0, exitsDuringConfirmation: Bool = false) {
            self.failingSave = failingSave
            self.exitsDuringConfirmation = exitsDuringConfirmation
            reader.setFile(config, at: LaunchSequenceTests.configPath)
            // Запущенный процесс: находится по маркеру и проходит проверку принадлежности.
            inspector.setCandidates(.success([LaunchSequenceTests.pid]))
            inspector.setTokens([.success(LaunchSequenceTests.token)], forPID: LaunchSequenceTests.pid)
            inspector.setTraits([.success(Self.traits())], forPID: LaunchSequenceTests.pid)
        }

        static func traits(marker: String? = LaunchSequenceTests.marker, path: String = LaunchSequenceTests.executable) -> ProcessTraits {
            var environment = LaunchSequenceTests.serviceVariables
            environment["WIREPROXY_MANAGER_TOKEN"] = marker
            return ProcessTraits(
                environment: environment, executablePath: path, userID: LaunchSequenceTests.user, startTime: LaunchSequenceTests.startTime)
        }

        var sequence: LaunchSequence {
            let preparation = ConfigPreparation(reader: RecordingReader(inner: reader, journal: journal)) { [self] in
                // Значение переменной меняется при каждом обращении к окружению приложения.
                let call = self.environmentCalls.withLock { value -> Int in
                    value += 1
                    return value
                }
                return ["WPM_FIXTURE_PASSWORD": "wpm-test-password-\(call)", "PATH": "/usr/bin", "GODEBUG": "wpm-test"]
            }
            var onTraits: (@Sendable () -> Void)?
            if exitsDuringConfirmation {
                let launcher = launcher
                onTraits = { launcher.terminate(pid: LaunchSequenceTests.pid, with: .exited(code: 3)) }
            }
            return LaunchSequence(
                preparation: preparation, preflight: RecordingPreflight(inner: preflight, journal: journal),
                addressProbe: RecordingProbe(inner: probe, journal: journal),
                recordStore: RecordingStore(inner: store, journal: journal, failingSave: failingSave),
                launcher: RecordingLauncher(inner: launcher, journal: journal),
                inspector: RecordingInspector(inner: inspector, journal: journal, onTraits: onTraits), logStore: log, clock: clock,
                currentUserID: LaunchSequenceTests.user, workingDirectory: LaunchSequenceTests.home,
                canonicalPath: { $0 == LaunchSequenceTests.binary ? LaunchSequenceTests.executable : nil },
                makeMarker: { LaunchSequenceTests.marker }, pause: { [self] in self.pauses.withLock { $0 += 1 } })
        }

        func start() -> LaunchSequence.Outcome {
            sequence.start(binaryPath: LaunchSequenceTests.binary, configPath: LaunchSequenceTests.configPath, output: output) {
                [self] termination in self.terminations.withLock { $0.append(termination) }
            }
        }

        var logTexts: [String] { log.allRecords.map { String(decoding: $0.text, as: UTF8.self) } }
    }

    static let listeners: [InstanceRecord.Listener] = [
        .init(kind: .http, host: "127.0.0.1", port: 18088), .init(kind: .socks5, host: "::1", port: 11080),
        .init(kind: .udpProxyTunnel, host: "127.0.0.1", port: 15353),
    ]
    static let launchingRecord = InstanceRecord.launching(
        bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: marker, executablePath: executable, listeners: listeners,
        proxies: [
            .init(
                kind: .http, host: "127.0.0.1", port: 18088, usernameVariable: "WIREPROXY_MANAGER_HTTP_USERNAME_1",
                passwordVariable: "WIREPROXY_MANAGER_HTTP_PASSWORD_1"),
            .init(kind: .socks5, host: "::1", port: 11080, usernameVariable: nil, passwordVariable: nil),
        ])
    static let runningRecord = launchingRecord.running(pid: pid, pidVersion: 777, processStartTime: startTime)

    // MARK: - Успешный запуск

    @Test func nineStepsRunInTheOrderOfTheContract() {
        let setup = Setup()

        guard case .launched = setup.start() else {
            Issue.record("the process was not launched")
            return
        }

        #expect(
            setup.journal.all == [
                "read files",  // 1 — 2: чтение, разбор, снимок и окружение
                "preflight",  // 3: предварительная проверка
                "check addresses",  // 4: занятость адресов
                "read files",  // 5: сверка файлов
                "save record launching",  // 6: запись намерения
                "launch",  // 7: запуск
                "find by marker", "token", "traits", "token",  // 8: подтверждение принадлежности
                "save record running",  // 9: запись дополнена
            ])
        #expect(setup.pauses.withLock { $0 } == 0)
    }

    @Test func successfulStartGivesTheManagedProcess() throws {
        let setup = Setup()

        guard case .launched(let process) = setup.start() else {
            Issue.record("the process was not launched")
            return
        }

        #expect(process.identity == Self.runningRecord)
        #expect(process.identity.isValid)
        #expect(process.token == Self.token)
        #expect(process.origin == .launched)
        #expect(process.startedAt == Date(timeIntervalSince1970: 1_796_040_001.25))
        #expect(process.listeners == Self.listeners)
        #expect(
            process.proxies == [
                ProxyEndpoint(
                    kind: .http, host: "127.0.0.1", port: 18088,
                    credentials: .present(ProxyCredentials(username: "wpm-test-http-user", password: "wpm-test-password-1")),
                    credentialVariables: ProxyCredentialVariables(
                        username: "WIREPROXY_MANAGER_HTTP_USERNAME_1", password: "WIREPROXY_MANAGER_HTTP_PASSWORD_1")),
                ProxyEndpoint(kind: .socks5, host: "::1", port: 11080, credentials: .none, credentialVariables: nil),
            ])
        #expect(process.output == .receiving)
        #expect(setup.store.content == .record(Self.runningRecord))
        // Учётных данных в записи экземпляра нет.
        #expect(!String(decoding: Self.runningRecord.encoded(), as: UTF8.self).contains("wpm-test"))
        // При успешной проверке записывается собственное сообщение приложения.
        #expect(setup.logTexts == ["Configuration validated"])
        #expect(setup.log.allRecords.first?.source == .manager)
        #expect(setup.log.allRecords.first?.timestamp == setup.clock.wallTime())
        // Проверены адреса всех локальных сервисов, каждый своим видом сокета.
        #expect(
            setup.probe.calls == [
                [
                    ListenAddress(host: "127.0.0.1", port: 18088, transport: .tcp), ListenAddress(host: "::1", port: 11080, transport: .tcp),
                    ListenAddress(host: "127.0.0.1", port: 15353, transport: .udp),
                ]
            ])
    }

    @Test func checkAndManagedProcessGetTheSameSnapshotAndVariables() throws {
        let setup = Setup()
        _ = setup.start()
        let check = try #require(setup.preflight.requests.first)
        let launch = try #require(setup.launcher.launches.first?.request)

        // Одни и те же байты снимка.
        #expect(check.snapshot == launch.standardInput)
        #expect(String(decoding: check.snapshot, as: UTF8.self).contains("Password = $WIREPROXY_MANAGER_HTTP_PASSWORD_1"))
        #expect(!String(decoding: check.snapshot, as: UTF8.self).contains("wpm-test"))
        // Окружение процесса проверки — только служебные переменные; управляемого — они же и маркер.
        #expect(check.environment == Self.serviceVariables)
        var expected = Self.serviceVariables
        expected["WIREPROXY_MANAGER_TOKEN"] = Self.marker
        #expect(launch.environment == expected)
        // Тот же исполняемый файл и рабочий каталог; аргументы — только `-c /dev/stdin`.
        #expect(check.executablePath == Self.executable)
        #expect(launch.executablePath == Self.executable)
        #expect(launch.arguments == ["-c", "/dev/stdin"])
        #expect(check.workingDirectory == Self.home && launch.workingDirectory == Self.home)
        #expect(setup.preflight.requests.count == 1 && setup.launcher.launches.count == 1)
    }

    @Test func variableChangedBetweenTheCheckAndTheLaunchComesWithTheCheckedValue() throws {
        let setup = Setup()
        _ = setup.start()

        // Окружение приложения прочитано один раз — при построении снимка.
        #expect(setup.environmentCalls.withLock { $0 } == 1)
        #expect(setup.preflight.requests.first?.environment["WIREPROXY_MANAGER_HTTP_PASSWORD_1"] == "wpm-test-password-1")
        #expect(setup.launcher.launches.first?.request.environment["WIREPROXY_MANAGER_HTTP_PASSWORD_1"] == "wpm-test-password-1")
    }

    @Test func smallerOutputBufferIsWrittenToTheLog() {
        let setup = Setup()
        setup.launcher.setOutputDiagnostic(.outputBufferSmallerThanRequested)

        guard case .launched = setup.start() else {
            Issue.record("the process was not launched")
            return
        }
        #expect(setup.logTexts == ["Configuration validated", "Process output buffer is smaller than requested."])
    }

    @Test func terminationOfTheProcessReachesTheCaller() {
        let setup = Setup()
        _ = setup.start()
        setup.launcher.terminate(pid: Self.pid, with: .exited(code: 0))

        #expect(setup.terminations.withLock { $0 } == [.exited(code: 0)])
        #expect(setup.output.ended)
    }

    @Test func terminationDuringTheLaunchIsHandledAfterTheRecordIsCompleted() {
        // Процесс завершился сам между подтверждением принадлежности и дополнением записи.
        let setup = Setup(exitsDuringConfirmation: true)
        // Вызывающая сторона, как и приложение, по событию завершения отвязывает экземпляр и убирает его запись.
        let binding = InstanceBinding(store: setup.store)
        #expect(binding.begin(marker: Self.marker))
        nonisolated(unsafe) let unsafeBinding = binding
        let outcome = setup.sequence.start(binaryPath: Self.binary, configPath: Self.configPath, output: setup.output) { termination in
            setup.journal.add("termination handled: \(termination)")
            _ = unsafeBinding.end(marker: Self.marker)
        }

        guard case .launched = outcome else {
            Issue.record("unexpected outcome: \(outcome)")
            return
        }
        // Событие завершения обработано после шага 9, а не посреди последовательности.
        #expect(Array(setup.journal.all.suffix(2)) == ["save record running", "termination handled: exited(code: 3)"])
        #expect(setup.journal.all.filter { $0.hasPrefix("termination handled") }.count == 1)
        // Записи завершившегося экземпляра не осталось: новый запуск не заблокирован.
        #expect(setup.store.content == .absent)
        #expect(binding.marker == nil)
    }

    @Test func terminationAfterTheLaunchIsDeliveredAtOnce() {
        let setup = Setup()
        _ = setup.start()
        #expect(setup.terminations.withLock { $0 }.isEmpty)

        setup.launcher.terminate(pid: Self.pid, with: .signaled(signal: 9))
        #expect(setup.terminations.withLock { $0 } == [.signaled(signal: 9)])
    }

    @Test func terminationBeforeAnUnconfirmedOutcomeIsNotLost() {
        // Процесс завершился при подтверждении, и принадлежность не подтверждена: событие всё равно доходит.
        let setup = Setup(exitsDuringConfirmation: true)
        setup.inspector.setTraits([.success(Setup.traits(marker: nil))], forPID: Self.pid)

        #expect(setup.start() == .unconfirmed(.absent))
        #expect(setup.terminations.withLock { $0 } == [.exited(code: 3)])
    }

    // MARK: - Подготовка и запуск раздельно (перезапуск, выход)

    @Test func preparationRunsTheFirstThreeStepsAndLaunchTheRest() throws {
        let setup = Setup()
        let sequence = setup.sequence

        // Подготовка — до остановки прежнего экземпляра: адреса и запись не трогаются.
        let prepared = try sequence.prepare(binaryPath: Self.binary, configPath: Self.configPath).get()
        #expect(setup.journal.all == ["read files", "preflight"])
        #expect(prepared.executablePath == Self.executable)
        #expect(prepared.configPath == Self.configPath)
        #expect(prepared.snapshot.listeners == Self.listeners)
        #expect(setup.store.content == .absent)

        guard case .launched(let process) = sequence.launch(prepared, output: setup.output, onTermination: { _ in }) else {
            Issue.record("the prepared snapshot was not launched")
            return
        }
        #expect(
            Array(setup.journal.all.dropFirst(2)) == [
                "check addresses", "read files", "save record launching", "launch", "find by marker", "token", "traits", "token",
                "save record running",
            ])
        #expect(process.identity == Self.runningRecord)
        // Процесс получил те байты, что прошли проверку; повторной проверки не было.
        #expect(setup.preflight.requests.count == 1)
        #expect(setup.launcher.launches.first?.request.standardInput == prepared.snapshot.canonicalText)
    }

    @Test func preparationReportsTheRefusalAndStartsNothing() {
        let refused = Setup(config: Self.wireguard + "[http]\nBindAddress = 0.0.0.0:18088\n")
        guard case .failure(.refused(.configurationRefused)) = refused.sequence.prepare(binaryPath: Self.binary, configPath: Self.configPath) else {
            Issue.record("the configuration was not refused")
            return
        }
        #expect(refused.journal.all == ["read files"])

        let rejected = Setup()
        rejected.preflight.setResults([.timedOut])
        #expect(
            rejected.sequence.prepare(binaryPath: Self.binary, configPath: Self.configPath)
                == .failure(.refused(.configurationRefused(.configurationCheckTimedOut(configFile: FilePath(Self.configPath))))))
        #expect(Self.nothingStarted(rejected))
    }

    @Test func preparedSnapshotIsCheckedAgainIfTheFilesChangedBeforeTheLaunch() throws {
        let setup = Setup()
        let sequence = setup.sequence
        let prepared = try sequence.prepare(binaryPath: Self.binary, configPath: Self.configPath).get()
        // Файл изменён после подготовки: допустимое содержимое проверяется заново и запускается.
        setup.reader.setFile(Self.wireguard + "[http]\nBindAddress = 127.0.0.1:18089\n", at: Self.configPath)

        guard case .launched(let process) = sequence.launch(prepared, output: setup.output, onTermination: { _ in }) else {
            Issue.record("the changed configuration was not launched")
            return
        }
        #expect(
            Array(setup.journal.all.prefix(7)) == [
                "read files", "preflight", "check addresses", "read files", "read files", "preflight", "check addresses",
            ])
        #expect(process.listeners == [.init(kind: .http, host: "127.0.0.1", port: 18089)])
        #expect(setup.preflight.requests.count == 2)

        // Недопустимое содержимое блокирует запуск.
        let blocked = Setup()
        let blockedSequence = blocked.sequence
        let earlier = try blockedSequence.prepare(binaryPath: Self.binary, configPath: Self.configPath).get()
        blocked.reader.setFile(Self.wireguard + "[http]\nBindAddress = 0.0.0.0:18088\n", at: Self.configPath)
        guard case .refused(.configurationRefused) = blockedSequence.launch(earlier, output: blocked.output, onTermination: { _ in }) else {
            Issue.record("the invalid configuration was not refused")
            return
        }
        #expect(Self.nothingStarted(blocked))
    }

    @Test func occupiedAddressIsFoundWhenThePreparedSnapshotIsLaunched() throws {
        let setup = Setup()
        let sequence = setup.sequence
        let prepared = try sequence.prepare(binaryPath: Self.binary, configPath: Self.configPath).get()
        setup.probe.setOccupied([ListenAddress(host: "127.0.0.1", port: 18088, transport: .tcp)])

        let outcome = sequence.launch(prepared, output: setup.output, onTermination: { _ in })

        #expect(outcome == .refused(.proxyAddressUnavailable(IPAddress("127.0.0.1").map { [SocketEndpoint(address: $0, port: 18088)] } ?? [])))
        #expect(Self.nothingStarted(setup))
    }

    @Test func cancelledLaunchSavesNoRecordAndStartsNoProcess() throws {
        let setup = Setup()
        let sequence = setup.sequence
        let prepared = try sequence.prepare(binaryPath: Self.binary, configPath: Self.configPath).get()

        #expect(sequence.launch(prepared, cancellation: Self.cancelled(), output: setup.output, onTermination: { _ in }) == .cancelled)
        #expect(Self.nothingStarted(setup))
        #expect(setup.journal.all == ["read files", "preflight"])

        // Отмена после проверки адресов и сверки, но до записи намерения.
        let late = Setup()
        let lateSequence = late.sequence
        let latePrepared = try lateSequence.prepare(binaryPath: Self.binary, configPath: Self.configPath).get()
        let afterTheComparison = LaunchCancellation()
        late.reader.onRead { _ in afterTheComparison.cancel() }
        let outcome = lateSequence.launch(latePrepared, cancellation: afterTheComparison, output: late.output, onTermination: { _ in })
        #expect(outcome == .cancelled)
        #expect(late.journal.all == ["read files", "preflight", "check addresses", "read files"])
        #expect(Self.nothingStarted(late))
    }

    @Test func cancelledPreparationRunsNoCheck() {
        // Отмена до предварительной проверки: процесс проверки не запускается.
        let setup = Setup()
        #expect(setup.sequence.prepare(binaryPath: Self.binary, configPath: Self.configPath, isCancelled: { true }) == .failure(.cancelled))
        #expect(setup.journal.all == ["read files"])
        #expect(setup.preflight.requests.isEmpty)
        #expect(setup.logTexts.isEmpty)

        // Через Start итог — «отменён», а не отказ.
        let started = Setup()
        let outcome = started.sequence.start(
            binaryPath: Self.binary, configPath: Self.configPath, cancellation: Self.cancelled(), output: started.output,
            onTermination: { _ in })
        #expect(outcome == .cancelled)
        #expect(started.journal.all == ["read files"])
        #expect(Self.nothingStarted(started))
    }

    @Test func checkEndedByTheCancellationIsNotARefusal() {
        // Отмена приходит, пока идёт проверка: её процесс завершён сигналом, но это не отказ конфигурации.
        let setup = Setup()
        let cancelled = Flag()
        setup.preflight.setResults([.rejected(.signal(9))])
        setup.preflight.onRun { cancelled.set() }

        #expect(
            setup.sequence.prepare(binaryPath: Self.binary, configPath: Self.configPath, isCancelled: { cancelled.isSet }) == .failure(.cancelled))

        let started = Setup()
        let late = LaunchCancellation()
        started.preflight.setResults([.rejected(.signal(9))])
        started.preflight.onRun { late.cancel() }
        let outcome = started.sequence.start(
            binaryPath: Self.binary, configPath: Self.configPath, cancellation: late, output: started.output, onTermination: { _ in })
        #expect(outcome == .cancelled)
        #expect(Self.nothingStarted(started))
        #expect(started.logTexts.isEmpty)
    }

    @Test func launchCancelledWhileTheRecordWasBeingSavedStartsNoProcessAndRemovesItsRecord() throws {
        // Отмена приходит после последней проверки перед шагом 6, во время сохранения записи намерения.
        let setup = Setup()
        let sequence = setup.sequence
        let prepared = try sequence.prepare(binaryPath: Self.binary, configPath: Self.configPath).get()
        let cancelled = LaunchCancellation()
        setup.store.onSave { _ in cancelled.cancel() }

        let outcome = sequence.launch(prepared, cancellation: cancelled, output: setup.output, onTermination: { _ in })

        #expect(outcome == .cancelled)
        #expect(
            setup.journal.all == ["read files", "preflight", "check addresses", "read files", "save record launching", "remove record"])
        #expect(setup.launcher.launches.isEmpty)
        #expect(setup.store.content == .absent)
    }

    @Test func cancelledLaunchDoesNotRemoveTheRecordOfAnotherInstance() throws {
        // К моменту отмены в хранилище запись другого экземпляра: она остаётся на месте.
        let setup = Setup()
        let sequence = setup.sequence
        let prepared = try sequence.prepare(binaryPath: Self.binary, configPath: Self.configPath).get()
        let foreign = InstanceRecord.launching(
            bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: "6F1B2C3D-0000-4000-8000-00000000F002", executablePath: Self.executable,
            listeners: Self.listeners, proxies: [])
        let cancelled = LaunchCancellation()
        setup.store.onSave { [store = setup.store] _ in
            store.setContent(.record(foreign))
            cancelled.cancel()
        }

        let outcome = sequence.launch(prepared, cancellation: cancelled, output: setup.output, onTermination: { _ in })

        #expect(outcome == .cancelled)
        #expect(setup.launcher.launches.isEmpty)
        #expect(setup.store.content == .record(foreign))
        #expect(!setup.journal.all.contains("remove record"))
    }

    /// Отмена, принятая до начала операции.
    static func cancelled() -> LaunchCancellation {
        let cancellation = LaunchCancellation()
        cancellation.cancel()
        return cancellation
    }

    // MARK: - Отказ до запуска

    static func nothingStarted(_ setup: Setup) -> Bool {
        setup.launcher.launches.isEmpty && setup.store.content == .absent
            && !setup.journal.all.contains { $0.hasPrefix("save record") || $0 == "launch" }
    }

    @Test(arguments: [
        (PreflightResult.rejected(.exitCode(1)), "Configuration rejected by wireproxy. File: /Users/tester/wireproxy/proxy.ini. Exit code: 1."),
        (.rejected(.exitCode(0)), "Configuration rejected by wireproxy. File: /Users/tester/wireproxy/proxy.ini. Exit code: 0."),
        (.rejected(.signal(9)), "Configuration rejected by wireproxy. File: /Users/tester/wireproxy/proxy.ini. Signal: 9."),
        (.timedOut, "Configuration check timed out. File: /Users/tester/wireproxy/proxy.ini."),
        (
            .notStarted(SystemErrorInfo(category: .posix, code: 13)),
            "Configuration check failed to start. File: /System/Volumes/Data/Users/tester/awg-wireproxy/build/wireproxy. Error: POSIX 13."
        ),
        (.notStarted(nil), "Configuration check failed to start."),
    ])
    func everyRefusalOfThePreflightStopsTheStartWithItsMessage(result: PreflightResult, text: String) {
        let setup = Setup()
        setup.preflight.setResults([result])

        let outcome = setup.start()

        guard case .refused(.configurationRefused(let message)) = outcome else {
            Issue.record("unexpected outcome: \(outcome)")
            return
        }
        #expect(MessageCatalogue.text(for: message) == text)
        #expect(result.refusalMessage(configPath: Self.configPath, executablePath: Self.executable) == message)
        // Адреса не проверялись, запись не создана, процесс не запущен, записи об успехе нет.
        #expect(setup.journal.all == ["read files", "preflight"])
        #expect(Self.nothingStarted(setup))
        // Отказ записан структурированным сообщением приложения (ревью US3, замечание 3).
        #expect(setup.logTexts == [text])
        #expect(setup.log.allRecords.map(\.source) == [.manager])
    }

    @Test func acceptedPreflightHasNoRefusalMessage() {
        #expect(PreflightResult.accepted.refusalMessage(configPath: Self.configPath, executablePath: Self.executable) == nil)
    }

    @Test func refusalOfTheConfigurationStopsTheStartBeforeThePreflight() {
        let setup = Setup(config: Self.wireguard + "[http]\nBindAddress = 0.0.0.0:18088\n")

        let outcome = setup.start()

        let endpoint = IPAddress("0.0.0.0").map { SocketEndpoint(address: $0, port: 18088) }
        let refusal = ConfigRefusal(.bindAddressNotAllowed, file: Self.configPath, section: .http, key: .bindAddress, endpoint: endpoint)
        #expect(outcome == .refused(.configurationRefused(refusal.message)))
        #expect(setup.journal.all == ["read files"])
        #expect(setup.preflight.requests.isEmpty)
        #expect(Self.nothingStarted(setup))
    }

    @Test func occupiedAddressesStopTheStartWithAllOfThem() {
        let setup = Setup()
        setup.probe.setOccupied([
            ListenAddress(host: "::1", port: 11080, transport: .tcp), ListenAddress(host: "127.0.0.1", port: 15353, transport: .udp),
            ListenAddress(host: "127.0.0.1", port: 9, transport: .tcp),
        ])

        let outcome = setup.start()

        guard case .refused(let notice) = outcome, case .proxyAddressUnavailable(let endpoints) = notice else {
            Issue.record("unexpected outcome: \(outcome)")
            return
        }
        #expect(endpoints.map(\.port) == [11080, 15353])
        #expect(MessageCatalogue.text(for: notice.message) == "Proxy address unavailable: [::1]:11080, 127.0.0.1:15353")
        #expect(setup.journal.all == ["read files", "preflight", "check addresses"])
        #expect(Self.nothingStarted(setup))
    }

    @Test func recordThatWasNotSavedMeansNoProcess() {
        let setup = Setup(failingSave: 1)

        let outcome = setup.start()

        // `Failed (launch error)`: процесс не запускается.
        #expect(outcome == .launchError(.launchFailed(nil)))
        #expect(MessageCatalogue.text(for: .launchFailed(nil)) == "Launch failed.")
        #expect(setup.launcher.launches.isEmpty)
        #expect(!setup.journal.all.contains("launch"))
        #expect(setup.store.content == .absent)
    }

    @Test func unknownBootSessionMeansNoProcess() {
        let setup = Setup()
        setup.inspector.setBootSessionUUID(nil)

        #expect(setup.start() == .launchError(.launchFailed(nil)))
        #expect(Self.nothingStarted(setup))
    }

    @Test func launchErrorRemovesTheRecordOfThatLaunch() {
        let setup = Setup()
        setup.launcher.failNextLaunch(with: ProcessLaunchFailure(error: SystemErrorInfo(category: .posix, code: 8)))

        let outcome = setup.start()

        guard case .launchError(let message) = outcome else {
            Issue.record("unexpected outcome: \(outcome)")
            return
        }
        #expect(
            MessageCatalogue.text(for: message)
                == "Launch failed. File: /System/Volumes/Data/Users/tester/awg-wireproxy/build/wireproxy. Error: POSIX 8.")
        #expect(setup.store.content == .absent)
        #expect(setup.journal.all.suffix(3) == ["save record launching", "launch", "remove record"])
    }

    // MARK: - Сверка файлов

    @Test func fileChangedAfterTheCheckIsCheckedAgainBeforeTheLaunch() throws {
        let setup = Setup()
        let changed = Self.wireguard + "[http]\nBindAddress = 127.0.0.1:18089\n"
        setup.reader.setResults(
            [
                .success(ConfigFileContent(path: Self.configPath, device: 1, inode: 100, data: Data(Self.config.utf8))),
                .success(ConfigFileContent(path: Self.configPath, device: 1, inode: 100, data: Data(changed.utf8))),
            ], at: Self.configPath)

        guard case .launched(let process) = setup.start() else {
            Issue.record("the process was not launched")
            return
        }

        // Новый снимок прошёл и разбор, и предварительную проверку, и проверку адресов.
        #expect(Array(setup.journal.all.prefix(8)) == [
            "read files", "preflight", "check addresses", "read files", "read files", "preflight", "check addresses", "read files",
        ])
        #expect(process.listeners == [.init(kind: .http, host: "127.0.0.1", port: 18089)])
        let launch = try #require(setup.launcher.launches.first?.request)
        #expect(setup.preflight.requests.last?.snapshot == launch.standardInput)
        #expect(String(decoding: launch.standardInput, as: UTF8.self).contains("127.0.0.1:18089"))
        #expect(setup.launcher.launches.count == 1)
    }

    @Test func fileThatKeepsChangingStopsTheStart() {
        let setup = Setup()
        let first = Result<ConfigFileContent, ConfigFileFailure>.success(
            ConfigFileContent(path: Self.configPath, device: 1, inode: 100, data: Data(Self.config.utf8)))
        let second = Result<ConfigFileContent, ConfigFileFailure>.success(
            ConfigFileContent(path: Self.configPath, device: 1, inode: 200, data: Data(Self.config.utf8)))
        setup.reader.setResults([first, second, first, second, first, second], at: Self.configPath)

        let refusal = ConfigRefusal(.changedAfterCheckRepeatedly, file: Self.configPath)
        #expect(setup.start() == .refused(.configurationRefused(refusal.message)))
        #expect(setup.preflight.requests.count == 3)
        #expect(Self.nothingStarted(setup))
    }

    // MARK: - Подтверждение принадлежности

    @Test func processThatCannotBeInspectedStaysUnconfirmed() {
        let setup = Setup()
        setup.inspector.setCandidates(.failure(.unavailable(systemErrorCode: EIO)))

        #expect(setup.start() == .unconfirmed(.unavailable))
        // Запись намерения остаётся: по ней процесс будет найден позже. Сигналов нет.
        #expect(setup.store.content == .record(Self.launchingRecord))
        #expect(setup.launcher.launches.count == 1)
        #expect(setup.pauses.withLock { $0 } == LaunchSequence.confirmationAttempts - 1)
        #expect(!setup.journal.all.contains("save record running"))
    }

    @Test func confirmationIsRepeatedUntilTheProcessIsSeen() {
        let setup = Setup()
        // Сразу после запуска процесс ещё не виден с маркером.
        setup.inspector.setTraits([.success(Setup.traits(marker: nil)), .success(Setup.traits(marker: nil)), .success(Setup.traits())], forPID: Self.pid)

        guard case .launched(let process) = setup.start() else {
            Issue.record("the process was not launched")
            return
        }
        #expect(process.token == Self.token)
        #expect(setup.pauses.withLock { $0 } == 2)
    }

    @Test func processWithoutTheMarkerOrWithAnotherPIDIsNotTakenForOwn() {
        let absent = Setup()
        absent.inspector.setTraits([.success(Setup.traits(marker: nil))], forPID: Self.pid)
        #expect(absent.start() == .unconfirmed(.absent))
        #expect(absent.store.content == .record(Self.launchingRecord))

        // Маркер найден у процесса с другим PID, чем у запущенного.
        let other = Setup()
        let foreign = ProcessToken(pid: 6001, pidVersion: 888, words: [0, 501, 20, 501, 20, 6001, 0, 888])
        other.inspector.setCandidates(.success([6001]))
        other.inspector.setTokens([.success(foreign)], forPID: 6001)
        other.inspector.setTraits([.success(Setup.traits())], forPID: 6001)
        #expect(other.start() == .unconfirmed(.ambiguous))
        #expect(other.store.content == .record(Self.launchingRecord))
    }

    @Test func recordThatWasNotCompletedLeavesTheProcessUnderControl() {
        let setup = Setup(failingSave: 2)

        guard case .launched(let process) = setup.start() else {
            Issue.record("the process was not launched")
            return
        }
        // Запись осталась в состоянии `launching`: процесс находится по маркеру.
        #expect(process.identity == Self.launchingRecord)
        #expect(process.token == Self.token)
        #expect(setup.store.content == .record(Self.launchingRecord))
    }
}
