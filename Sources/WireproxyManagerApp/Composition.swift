import AppKit
import WireproxyCore
import WireproxySystem

/// Композиция приложения: создаёт объекты и связывает их с интерфейсом.
/// Собственной логики управления процессом здесь нет.
@MainActor
final class Composition {
    /// Блокировка единственного экземпляра удерживается до конца работы приложения.
    private var instanceLock: FileInstanceLock?
    private var statusItem: NSStatusItem?
    #if WPM_TEST_BUILD
    private var earlyCheck: EarlyCheckWiring?
    #endif

    func start() {
        // Обычная сборка всегда использует штатный каталог приложения: иначе
        // вторую копию можно было бы запустить в обход блокировки
        // единственного экземпляра (R-09).
        let directory: AppDirectory
        #if WPM_TEST_BUILD
        // Явно выделенная тестовая сборка (`swift build -Xswiftc -DWPM_TEST_BUILD`)
        // работает только в отдельном временном каталоге из переменной
        // `WPM_APP_DIRECTORY`. Без такого каталога она завершается здесь: до
        // блокировки, до создания и открытия чего-либо в штатном каталоге.
        switch TestBuildIsolation.appDirectory(
            path: ProcessInfo.processInfo.environment["WPM_APP_DIRECTORY"],
            temporaryRoots: TestBuildIsolation.systemTemporaryRoots(),
            standardDirectory: AppDirectory.defaultURL().path)
        {
        case .success(let path):
            directory = AppDirectory(url: URL(fileURLWithPath: path, isDirectory: true))
        case .failure(let failure):
            fputs(
                "TEST BUILD refused to start: WPM_APP_DIRECTORY must name an existing separate temporary directory (\(failure)).\n",
                stderr)
            exit(64)
        }
        #else
        directory = AppDirectory(url: AppDirectory.defaultURL())
        #endif

        // Блокировка берётся до создания значка и до любого обращения к записи
        // экземпляра и логам (R-09).
        let lock = FileInstanceLock.forApplication(directory: directory)
        let decision = StartupDecision.evaluate(lock: lock, lockFilePath: directory.lockFileURL.path)

        if let message = decision.message {
            showStartupFailure(message)
        }
        if let code = decision.exitCode {
            exit(code)
        }
        decision.whenProceeding {
            instanceLock = lock
            installStatusItem()
            #if WPM_TEST_BUILD
            installEarlyCheck(directory: directory)
            #endif
        }
    }

    /// Окно с сообщением каталога; в лог оно не записывается (R-09, R-26).
    private func showStartupFailure(_ message: DiagnosticMessage) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = MessageCatalogue.text(for: message)
        alert.addButton(withTitle: "Quit")
        NSApplication.shared.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// Значок-заглушка: состояние и команды появляются вместе с историей 1.
    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "circle", accessibilityDescription: "Wireproxy stopped")
        let menu = NSMenu()
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }
}

#if WPM_TEST_BUILD
// MARK: - Временная связка для ранних проверок (T043, T068)
//
// Есть только в тестовой сборке и удаляется в T087. Супервизора ещё нет:
// Start идёт через полную последовательность запуска `LaunchSequence` —
// канонический снимок, предварительная проверка, проверка адресов, запись
// намерения, — Stop отправляет `SIGINT` по токену. Собственной логики
// управления процессом здесь нет — только вызовы протестированных компонентов.
//
// По умолчанию связка запускает и берёт под управление только заглушку
// `FakeWireproxy`, собранную вместе с этой тестовой сборкой: её контрольная
// сумма записана в Info.plist. Другой исполняемый файл — эталонная сборка —
// запускается, только если пользователь явно задал переменную
// `WPM_EARLY_CHECK_ALLOW_REFERENCE=1`, и тоже только через `LaunchSequence`.
// Пути берутся из тестового домена настроек.

/// Собственные сообщения приложения, которые последовательность запуска
/// записывает в лог: до истории 3 хранилища логов нет, связка их печатает.
private struct EarlyCheckLogStore: LogStore {
    func appendOutputLine(_ line: Data, receivedAt: Date) {}

    func appendMessage(_ message: DiagnosticMessage, createdAt: Date) {
        print("EarlyCheck: log: \(MessageCatalogue.text(for: message))")
        fflush(stdout)
    }

    func latestRecords(limit: Int) -> [StoredLogRecord] { [] }
}

extension Composition {
    fileprivate func installEarlyCheck(directory: AppDirectory) {
        guard let menu = statusItem?.menu else { return }
        let status = NSMenuItem(title: "Process: —", action: nil, keyEquivalent: "")
        status.isEnabled = false
        let wiring = EarlyCheckWiring(directory: directory) { text in
            status.title = "Process: \(text)"
            print("EarlyCheck: \(text)")
            fflush(stdout)
        }
        let start = NSMenuItem(title: "Start", action: #selector(EarlyCheckWiring.start), keyEquivalent: "")
        start.target = wiring
        let stop = NSMenuItem(title: "Stop", action: #selector(EarlyCheckWiring.stop), keyEquivalent: "")
        stop.target = wiring
        let header = NSMenuItem(title: "TEST BUILD — early checks", action: nil, keyEquivalent: "")
        header.isEnabled = false
        for (index, item) in [header, status, start, stop, NSMenuItem.separator()].enumerated() {
            menu.insertItem(item, at: index)
        }
        earlyCheck = wiring
        // PID приложения нужен для проверки восстановления: аварийно завершается именно этот процесс.
        print("EarlyCheck: test build PID \(getpid()), app directory \(directory.url.path)")
        fflush(stdout)
        wiring.recover()

        // Те же действия без меню — для проверки связки из терминала.
        let arguments = CommandLine.arguments
        if arguments.contains("--early-check-start") { wiring.start() }
        if arguments.contains("--early-check-stop") {
            wiring.exitWhenStopped = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { wiring.stopWhenStarted() }
        }
    }
}

@MainActor
final class EarlyCheckWiring: NSObject {
    private let report: (String) -> Void
    private let settings: (any SettingsStore)?
    private let store: InstanceRecordFileStore
    /// Экземпляр под управлением: события завершения и очистка записи привязаны к нему.
    private let binding: InstanceBinding
    /// Сборка последовательностей запуска — одна на всё время жизни связки:
    /// предварительная проверка у всех команд Start общая.
    private let sequences: SystemLaunchSequenceFactory
    private let inspector = SystemProcessInspector()
    private let sender = AuditTokenSignalSender()
    private var exitMonitor: ProcessExitMonitor?
    /// Последовательность запуска выполняется: команды Start и Stop не принимаются.
    private var isStarting = false
    /// Stop отправлен: завершение процесса — итог команды, а не сбой.
    private var stopRequested = false
    var exitWhenStopped = false

    init(directory: AppDirectory, report: @escaping (String) -> Void) {
        self.report = report
        // Отдельный тестовый домен настроек — файл во временном каталоге приложения.
        settings = UserDefaultsSettingsStore(suiteName: directory.url.appendingPathComponent("early-check-settings").path)
        store = InstanceRecordFileStore(directory: directory)
        binding = InstanceBinding(store: store)
        sequences = SystemLaunchSequenceFactory(recordStore: store, logStore: EarlyCheckLogStore())
    }

    private var verifier: OwnershipVerifier {
        OwnershipVerifier(inspector: inspector, currentUserID: getuid())
    }

    /// Исполняемый файл из тестового домена настроек и разрешение на его запуск.
    private enum Executable {
        /// Заглушка, собранная вместе с тестовой сборкой.
        case knownStub(path: String)
        /// Другой исполняемый файл; запуск разрешён пользователем явно.
        case allowedOther(path: String)
        case notAllowed
        case notSet
    }

    private var executable: Executable {
        guard let path = settings?.string(for: .binaryPath) else { return .notSet }
        let checksum = Bundle.main.object(forInfoDictionaryKey: "WPMTestStubSHA256") as? String
        if let stub = TestBuildIsolation.knownFile(path: path, expectedSHA256: checksum) { return .knownStub(path: stub.path) }
        guard ProcessInfo.processInfo.environment["WPM_EARLY_CHECK_ALLOW_REFERENCE"] == "1",
            let canonical = SystemProcessInspector.canonicalPath(of: path)
        else { return .notAllowed }
        return .allowedOther(path: canonical)
    }

    /// При запуске приложения: запись экземпляра и проверка принадлежности.
    /// При любом исходе, кроме «свой» и «отсутствует», запись остаётся, Start
    /// отклоняется, сигналы не отправляются.
    func recover() {
        switch store.read() {
        case .absent:
            report("Stopped")
        case .unavailable:
            report("Instance record unavailable: record kept, Start blocked, no signals")
        case .record(let record):
            // Под управление берётся только процесс разрешённого исполняемого файла.
            let allowedPath: String? =
                switch executable {
                case .knownStub(let path), .allowedOther(let path): path
                case .notAllowed, .notSet: nil
                }
            guard record.executablePath == allowedPath else {
                return report("Instance record is not for the allowed executable: record kept, Start blocked, no signals")
            }
            let marker = record.launchMarker
            // Подписка на завершение создаётся до подтверждения принадлежности.
            if let pid = record.pid { watchExit(of: pid, marker: marker) }
            switch verifier.check(record) {
            case .own(let owned):
                if exitMonitor == nil { watchExit(of: owned.token.pid, marker: marker) }
                guard binding.begin(marker: marker), binding.confirm(marker: marker, token: owned.token) else { return }
                let running = record.running(
                    pid: owned.token.pid, pidVersion: owned.token.pidVersion, processStartTime: owned.traits.startTime)
                if running != record, (try? store.save(running)) == nil {
                    report("Instance record was not updated to running")
                }
                report("Running (PID \(owned.token.pid), pid version \(owned.token.pidVersion), recovered)")
            case .absent:
                cancelExitMonitor()
                let removed = (try? store.remove(ifLaunchMarkerIs: marker)) ?? false
                report(removed ? "Stopped (stale instance record removed)" : "Stale instance record was not removed: Start blocked")
            case .unavailable:
                cancelExitMonitor()
                report("Previous process cannot be verified (unavailable): record kept, Start blocked, no signals")
            case .ambiguous:
                cancelExitMonitor()
                report("Previous process cannot be verified (ambiguous): record kept, Start blocked, no signals")
            }
        }
    }

    @objc func start() {
        guard !isStarting, binding.marker == nil else { return report("Start ignored: an instance is starting or under control") }
        guard case .absent = store.read() else { return report("Start refused: instance record exists") }
        guard let config = settings?.string(for: .configPath) else {
            return report("Start refused: paths are not set in the test settings domain")
        }
        let binary: String
        switch executable {
        case .notSet:
            return report("Start refused: paths are not set in the test settings domain")
        case .notAllowed:
            return report("Start refused: the executable is not the known test stub")
        case .knownStub(let path):
            binary = path
            report("Starting (known test stub)")
        case .allowedOther(let path):
            binary = path
            report("Starting (another executable, allowed by WPM_EARLY_CHECK_ALLOW_REFERENCE)")
        }

        // Маркер задаётся здесь: событие завершения приходит с маркером своего экземпляра.
        let marker = UUID().uuidString
        guard binding.begin(marker: marker) else { return report("Start ignored: an instance is starting or under control") }
        isStarting = true
        stopRequested = false
        let sequence = sequences.sequence(marker: marker)
        // Предварительная проверка может занять до 10 секунд: меню при этом не останавливается.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = sequence.start(binaryPath: binary, configPath: config, output: DiscardingOutputConsumer()) { termination in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.processEnded(marker: marker, termination) }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finishStart(marker: marker, outcome) }
            }
        }
    }

    private func finishStart(marker: String, _ outcome: LaunchSequence.Outcome) {
        isStarting = false
        switch outcome {
        case .launched(let process):
            // Событие завершения, пришедшее во время запуска, последовательность
            // передаёт до своего итога: тогда экземпляр уже отвязан, и итог не применяется.
            guard let token = process.token, binding.confirm(marker: marker, token: token) else { return }
            let listeners = process.listeners.map { "\($0.kind.rawValue) \($0.host):\($0.port)" }.joined(separator: ", ")
            report("Running (PID \(token.pid), pid version \(token.pidVersion), started; listeners: \(listeners))")
        case .refused(let notice):
            _ = binding.end(marker: marker)
            report("Stopped. Start refused: \(MessageCatalogue.text(for: notice.message))")
        case .launchError(let message):
            _ = binding.end(marker: marker)
            report("Failed (launch error): \(MessageCatalogue.text(for: message))")
        case .unconfirmed(let check):
            // Процесс уже завершился: событие завершения обработано раньше итога.
            guard binding.marker == marker else { return }
            // Экземпляр остаётся привязанным без токена: сигналов нет, запись сохраняется.
            report("Start failed: the process was not confirmed as own (\(check)); record kept, no signals")
        }
    }

    @objc func stop() {
        guard !isStarting, let marker = binding.marker, let token = binding.token else {
            report("Stop ignored: no process under control")
            if exitWhenStopped, !isStarting { exit(0) }
            return
        }
        // Сигнал — только по токену экземпляра.
        switch sender.send(.interrupt, to: token) {
        case .delivered:
            stopRequested = true
            report("Stopping (SIGINT sent by audit token to PID \(token.pid))")
        case .noSuchProcess:
            stopRequested = true
            processEnded(marker: marker, .unknown)
        case .failed(let code):
            report("Stop failed: signal error \(code.map(String.init) ?? "unknown")")
        }
    }

    /// Stop после того, как последовательность запуска завершилась.
    func stopWhenStarted() {
        guard isStarting else { return stop() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.stopWhenStarted() }
    }

    private func watchExit(of pid: Int32, marker: String) {
        exitMonitor = ProcessExitMonitor(pid: pid) { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.processEnded(marker: marker, .unknown) }
            }
        }
    }

    private func cancelExitMonitor() {
        exitMonitor?.cancel()
        exitMonitor = nil
    }

    /// Событие завершения экземпляра с этим маркером. Запоздавшее событие
    /// другого экземпляра ничего не меняет.
    private func processEnded(marker: String, _ termination: ProcessTermination) {
        guard binding.end(marker: marker) else { return }
        cancelExitMonitor()
        let cause =
            switch termination {
            case .exited(let code): "exit code \(code)"
            case .signaled(let signal): "signal \(signal)"
            case .unknown: "recovered process ended"
            }
        report(stopRequested ? "Stopped (\(cause))" : "Failed: the process ended without a Stop command (\(cause))")
        stopRequested = false
        if exitWhenStopped { exit(0) }
    }
}
#endif
