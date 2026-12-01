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
// MARK: - Временная связка для ранних проверок 1 и 2 (T043)
//
// Есть только в тестовой сборке и удаляется в T087. Start и Stop идут напрямую
// через адаптеры запуска, записи экземпляра, сведений о процессе и сигналов,
// без супервизора. Собственной логики управления процессом здесь нет — только
// вызовы протестированных компонентов.
//
// Связка запускает и берёт под управление только заглушку `FakeWireproxy` и
// передаёт ей только искусственную конфигурацию: оба файла собраны вместе с
// этой тестовой сборкой, их контрольные суммы записаны в её Info.plist. Пути
// берутся из тестового домена настроек; имя файла и символические ссылки
// значения не имеют — сверяется содержимое. Запуск эталонной сборки через
// связку запрещён до перевода на последовательность запуска в T068.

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
        let start = NSMenuItem(title: "Start test stub", action: #selector(EarlyCheckWiring.start), keyEquivalent: "")
        start.target = wiring
        let stop = NSMenuItem(title: "Stop test stub", action: #selector(EarlyCheckWiring.stop), keyEquivalent: "")
        stop.target = wiring
        let header = NSMenuItem(title: "TEST BUILD — early checks", action: nil, keyEquivalent: "")
        header.isEnabled = false
        for (index, item) in [header, status, start, stop, NSMenuItem.separator()].enumerated() {
            menu.insertItem(item, at: index)
        }
        earlyCheck = wiring
        // PID приложения нужен для проверки 2: аварийно завершается именно этот процесс.
        print("EarlyCheck: test build PID \(getpid()), app directory \(directory.url.path)")
        fflush(stdout)
        wiring.recover()

        // Те же действия без меню — для проверки связки из терминала.
        let arguments = CommandLine.arguments
        if arguments.contains("--early-check-start") { wiring.start() }
        if arguments.contains("--early-check-stop") {
            wiring.exitWhenStopped = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { wiring.stop() }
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
    private let inspector = SystemProcessInspector()
    private let sender = AuditTokenSignalSender()
    private let launcher = FoundationProcessLauncher()
    private var exitMonitor: ProcessExitMonitor?
    var exitWhenStopped = false

    init(directory: AppDirectory, report: @escaping (String) -> Void) {
        self.report = report
        // Отдельный тестовый домен настроек — файл во временном каталоге приложения.
        settings = UserDefaultsSettingsStore(suiteName: directory.url.appendingPathComponent("early-check-settings").path)
        store = InstanceRecordFileStore(directory: directory)
        binding = InstanceBinding(store: store)
    }

    private var verifier: OwnershipVerifier {
        OwnershipVerifier(inspector: inspector, currentUserID: getuid())
    }

    /// Файл из тестового домена настроек, содержимое которого совпадает с
    /// контрольной суммой из Info.plist тестовой сборки.
    private func knownFile(_ key: SettingsKey, checksumKey: String) -> TestBuildIsolation.KnownFile? {
        guard let path = settings?.string(for: key) else { return nil }
        return TestBuildIsolation.knownFile(
            path: path, expectedSHA256: Bundle.main.object(forInfoDictionaryKey: checksumKey) as? String)
    }

    private var knownStub: TestBuildIsolation.KnownFile? { knownFile(.binaryPath, checksumKey: "WPMTestStubSHA256") }
    private var knownConfiguration: TestBuildIsolation.KnownFile? {
        knownFile(.configPath, checksumKey: "WPMTestConfigSHA256")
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
            // Под управление берётся только известная заглушка.
            guard let stub = knownStub, record.executablePath == stub.path else {
                return report("Instance record is not for the known test stub: record kept, Start blocked, no signals")
            }
            let marker = record.launchMarker
            // Подписка на завершение создаётся до подтверждения принадлежности.
            if let pid = record.pid { watchExit(of: pid, marker: marker) }
            switch verifier.check(record) {
            case .own(let owned):
                if exitMonitor == nil { watchExit(of: owned.token.pid, marker: marker) }
                adopt(owned, record: record, note: "recovered")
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
        guard binding.marker == nil else { return report("Start ignored: an instance is already under control") }
        guard case .absent = store.read() else { return report("Start refused: instance record exists") }
        guard settings?.string(for: .binaryPath) != nil, settings?.string(for: .configPath) != nil else {
            return report("Start refused: paths are not set in the test settings domain")
        }
        guard let stub = knownStub else { return report("Start refused: the executable is not the known test stub") }
        guard let configuration = knownConfiguration else {
            return report("Start refused: the configuration is not the known artificial one")
        }
        guard let session = inspector.bootSessionUUID() else { return report("Start refused: boot session unavailable") }

        // Запись намерения — до запуска процесса. Если сохранение не
        // подтверждено, процесс не запускается.
        let marker = UUID().uuidString
        let record = InstanceRecord.launching(
            bootSessionUUID: session, launchMarker: marker, executablePath: stub.path, listeners: [], proxies: [])
        do {
            try store.save(record)
        } catch {
            // Запись этого запуска могла успеть появиться: процесса под неё нет.
            _ = try? store.remove(ifLaunchMarkerIs: marker)
            return report("Start failed: instance record was not saved, nothing was launched")
        }
        guard binding.begin(marker: marker) else { return report("Start ignored: an instance is already under control") }
        let request = ProcessLaunchRequest(
            executablePath: stub.path, arguments: ["-c", "/dev/stdin"],
            environment: [OwnershipVerifier.markerVariable: marker], standardInput: configuration.contents,
            workingDirectory: NSHomeDirectory())
        do {
            _ = try launcher.launch(request, output: DiscardingOutputConsumer()) { [weak self] termination in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.processEnded(marker: marker, termination) }
                }
            }
        } catch {
            _ = binding.end(marker: marker)
            return report("Start failed: launch error")
        }

        // Подтверждение принадлежности: процесс находится по маркеру в окружении.
        var check = verifier.check(record)
        for _ in 0..<20 {
            if case .own = check { break }
            usleep(50_000)
            check = verifier.check(record)
        }
        guard case .own(let owned) = check else {
            return report("Start failed: the process was not confirmed as own (record kept, no signals)")
        }
        adopt(owned, record: record, note: "started")
    }

    @objc func stop() {
        guard let marker = binding.marker, let token = binding.token else {
            report("Stop ignored: no process under control")
            if exitWhenStopped { exit(0) }
            return
        }
        // Сигнал — только по токену экземпляра.
        switch sender.send(.interrupt, to: token) {
        case .delivered: report("Stopping (SIGINT sent by audit token to PID \(token.pid))")
        case .noSuchProcess: processEnded(marker: marker, .unknown)
        case .failed(let code): report("Stop failed: signal error \(code.map(String.init) ?? "unknown")")
        }
    }

    private func adopt(_ owned: OwnedProcess, record: InstanceRecord, note: String) {
        let marker = record.launchMarker
        guard binding.marker == marker || binding.begin(marker: marker),
            binding.confirm(marker: marker, token: owned.token)
        else { return report("Process ignored: another instance is under control") }
        let running = record.running(
            pid: owned.token.pid, pidVersion: owned.token.pidVersion, processStartTime: owned.traits.startTime)
        if running != record, (try? store.save(running)) == nil {
            report("Instance record was not updated to running")
        }
        report("Running (PID \(owned.token.pid), pid version \(owned.token.pidVersion), \(note))")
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
        switch termination {
        case .exited(let code): report("Stopped (exit code \(code))")
        case .signaled(let signal): report("Stopped (signal \(signal))")
        case .unknown: report("Stopped (recovered process ended)")
        }
        if exitWhenStopped { exit(0) }
    }
}
#endif
