import AppKit
import WireproxyCore
import WireproxySystem

/// Композиция приложения: создаёт объекты и связывает их с интерфейсом.
/// Собственной логики управления процессом здесь нет: командами занимается
/// супервизор, отображением — модель меню.
@MainActor
package final class Composition {
    /// Блокировка единственного экземпляра удерживается до конца работы приложения.
    private var instanceLock: FileInstanceLock?
    private var statusItem: StatusItemController?
    private var supervisor: Supervisor?
    private var settingsStore: (any SettingsStore)?
    private var settingsWindow: SettingsWindowController?
    /// Хранилище логов: защита проверена при его создании, до первого обращения к логам (R-14).
    private var logStore: SegmentedLogStore?
    private var logFeed: LogFeed?
    private var logWindow: LogWindowController?
    /// Показатели процесса: собираются только при открытом меню (FR-030, FR-031).
    private var metrics: MetricsSession?
    /// Планировщик проверок соединения (R-12).
    private var scheduler: CheckScheduler?
    private var wakeObserver: WakeObserver?
    /// Последнее состояние, опубликованное супервизором.
    private var status = SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil)
    /// Состояния соединения, опубликованные планировщиком, и период работы
    /// процесса по последнему состоянию супервизора: показан снимок только этого периода.
    private var connectivity = ShownConnectivity()
    /// Выход запрошен командой Quit, а не системой (R-21).
    private var quitRequestedByUser = false
    /// Команда Start, поставленная сборкой: восстановление управления и
    /// автоматический запуск (FR-001 003). Приложение её не ждёт; тесты ждут
    /// её конца, прежде чем проверять итог.
    private var startup: Task<CommandResult, Never>?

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
            assemble(directory: directory, store: Self.settingsStore(directory: directory))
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

    /// Собирает истории 1 — 3: настройки, хранилище логов, супервизор,
    /// планировщик проверок соединения, значок с меню, окно логов,
    /// восстановление управления и автоматический запуск.
    /// Каталог приложения и хранилище настроек передаются параметрами: тест
    /// обхода состояния (R-19) собирает ту же композицию во временном каталоге.
    package func assemble(directory: AppDirectory, store: any SettingsStore) {
        settingsStore = store
        // Хранилище логов создаётся первым: проверка защиты каталога `Logs/` и
        // сегментов — до первого чтения и записи логов (R-14, FR-036). При отказе
        // записи отбрасываются, а управление процессом и проверки работают как обычно.
        let feed = LogFeed { [weak self] in MainActor.assumeIsolated { self?.logWindow?.deliverNewRecords() } }
        logFeed = feed
        let logStore = SegmentedLogStore(logs: directory.logsURL) { event in feed.received(event) }
        self.logStore = logStore
        // Записи приложения — через ограниченную очередь: запись в файл не задерживает
        // команды супервизора и планировщика и доставку события завершения процесса.
        let messages = QueuedLogStore(logStore)
        // Проверка соединения — только через прокси работающего процесса, с системной проверкой сертификата.
        let scheduler = CheckScheduler(
            probe: SystemConnectivityProbe.make(), clock: SystemClock(), logStore: messages, checkURL: Settings.load(from: store).checkURL,
            onChange: { [weak self] connectivity in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.connectivityChanged(connectivity) }
                }
            })
        self.scheduler = scheduler
        let supervisor = SystemSupervisor.make(
            directory: directory, settings: store, logStore: messages,
            // Вывод каждого запущенного процесса — через свой сборщик строк в хранилище.
            makeOutput: { LogPipeline(store: logStore, state: logStore.state, clock: SystemClock()) },
            onChange: { [weak self] status in
                // Планировщик узнаёт о состоянии сразу, из исполнителя супервизора; применяет — в своём.
                let period = scheduler.supervisorStatusPublished(status)
                // Супервизор публикует состояние из своего исполнителя; интерфейс — в главном потоке.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.statusChanged(status, in: period) }
                }
            })
        self.supervisor = supervisor
        statusItem = StatusItemController(
            actions: .init(
                start: { Task { _ = await supervisor.start() } }, stop: { Task { _ = await supervisor.stop() } },
                restart: { Task { _ = await supervisor.restart() } }, checkNow: { Task { _ = await scheduler.checkNow() } },
                viewLogs: { [weak self] in self?.showLogs() }, settings: { [weak self] in self?.showSettings() },
                quit: { [weak self] in self?.quit() },
                menuOpened: { [weak self] in
                    guard let self else { return }
                    self.metrics?.menuOpened(self.status)
                },
                menuClosed: { [weak self] in self?.metrics?.menuClosed() }))
        // Показатели процесса: таймер в очереди часов, обработка — в главном потоке
        // в общих режимах цикла событий, чтобы обновления шли при открытом меню (R-13).
        metrics = MetricsSession(
            reader: RusageReader(), inspector: SystemProcessInspector(), clock: SystemClock(),
            deliver: { block in RunLoop.main.perform(inModes: [.common], block: block) },
            onChange: { [weak self] _ in self?.refreshMenu() })
        // Выход из сна: прежний результат устарел, проверка — через 5 секунд (FR-029).
        wakeObserver = WakeObserver { Task { await scheduler.systemDidWake() } }
        refreshMenu()
        // Восстановление управления и автоматический запуск при запуске
        // приложения: команда Start сама начинается с проверки прежнего
        // экземпляра (FR-013 MVP, FR-001 003).
        startup = Task { await supervisor.start() }
        #if WPM_TEST_BUILD
        installTestBuildAids(directory: directory, supervisor: supervisor)
        #endif
    }

    /// Хранилище настроек. Обычная сборка использует домен приложения; тестовая
    /// — файл в своём временном каталоге, чтобы не трогать настройки пользователя.
    private static func settingsStore(directory: AppDirectory) -> any SettingsStore {
        #if WPM_TEST_BUILD
        if let store = UserDefaultsSettingsStore(suiteName: directory.url.appendingPathComponent("settings").path) {
            return store
        }
        #endif
        return UserDefaultsSettingsStore()
    }

    private func statusChanged(_ status: SupervisorStatus, in period: RunningPeriod) {
        self.status = status
        // Состояния соединения прежнего периода работы больше не хранятся и не показываются.
        connectivity.statusChanged(in: period)
        metrics?.statusChanged(status)
        refreshMenu()
        logWindow?.update(status)
    }

    private func connectivityChanged(_ snapshot: ConnectivitySnapshot) {
        connectivity.snapshotChanged(snapshot)
        refreshMenu()
    }

    /// Передаёт состояние в меню и значок.
    private func refreshMenu() {
        let settings = settingsStore.map(Settings.load(from:))
        let model = MenuModel(
            status: status, hasPaths: settings?.binaryPath != nil && settings?.configPath != nil, connectivity: connectivity.snapshot,
            metrics: metrics?.snapshot)
        statusItem?.apply(model)
        #if WPM_TEST_BUILD
        let connection = model.proxyLines.map { $0.text + ($0.detail.map { " (\($0))" } ?? "") }.joined(separator: "; ")
        print(
            "Status: \(model.statusLine)" + (model.noticeLine.map { " | \($0)" } ?? "") + (model.hintLine.map { " | \($0)" } ?? "")
                + " | \(connection) | icon: \(model.icon.accessibilityDescription)")
        fflush(stdout)
        #endif
    }

    /// View Logs: доступна в любом состоянии (FR-034).
    private func showLogs() {
        guard let logStore, let logFeed else { return }
        if logWindow == nil { logWindow = LogWindowController(store: logStore, feed: logFeed) }
        logWindow?.show(status: status)
    }

    private func showSettings() {
        guard let settingsStore else { return }
        if settingsWindow == nil {
            // Изменение путей не влияет на работающий процесс; меняется только доступность Start.
            // Изменение адреса проверки заменяет метку поколения и начинает проверку (FR-043).
            settingsWindow = SettingsWindowController(store: settingsStore) { [weak self] in self?.settingsChanged() }
        }
        settingsWindow?.show()
    }

    private func settingsChanged() {
        refreshMenu()
        guard let settingsStore, let scheduler else { return }
        let checkURL = Settings.load(from: settingsStore).checkURL
        Task { await scheduler.checkURLChanged(checkURL) }
    }

    // MARK: - Завершение приложения (R-21)

    /// Команда Quit из меню: выход по инициативе пользователя.
    private func quit() {
        quitRequestedByUser = true
        NSApplication.shared.terminate(nil)
    }

    /// Ответ на запрос завершения. Если процессом управляет супервизор,
    /// решение откладывается до окончания остановки.
    func terminationReply(_ reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        let initiator: QuitInitiator = quitRequestedByUser ? .user : .system
        quitRequestedByUser = false
        guard let supervisor else { return .terminateNow }
        Task.detached {
            let allowed = await supervisor.prepareToQuit(initiator)
            // Пока решение отложено, AppKit ждёт во вложенном цикле событий.
            // Ответ ставится блоком цикла событий, а не главной очереди GCD:
            // она не обслуживается повторно, если завершение запрошено из её блока.
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated { reply(allowed) }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        return .terminateLater
    }
}

#if WPM_TEST_BUILD
// MARK: - Помощь ручным и пробным проверкам в тестовой сборке
//
// Только в тестовой сборке: пометка в меню и действия из аргументов командной
// строки, чтобы проверить собранное приложение без нажатий в меню. Команды
// идут в тот же супервизор, что и команды меню.

extension Composition {
    fileprivate func installTestBuildAids(directory: AppDirectory, supervisor: Supervisor) {
        let header = NSMenuItem(title: "TEST BUILD", action: nil, keyEquivalent: "")
        header.isEnabled = false
        statusItem?.menu?.insertItem(header, at: 0)
        print("TestBuild: PID \(getpid()), app directory \(directory.url.path)")
        fflush(stdout)

        let arguments = CommandLine.arguments
        let startup = startup
        Task {
            // Команды из аргументов — после команды Start, поставленной сборкой.
            _ = await startup?.value
            if arguments.contains("--test-start") { _ = await supervisor.start() }
            if arguments.contains("--test-restart") { _ = await supervisor.restart() }
            if arguments.contains("--test-stop") { _ = await supervisor.stop() }
            if arguments.contains("--test-quit") {
                // Выход той же командой, что и Quit в меню, и так же — из цикла событий.
                CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                    MainActor.assumeIsolated { self.quit() }
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        }
    }
}
#endif
