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
    /// Последнее состояние, опубликованное супервизором.
    private var status = SupervisorStatus(process: .stopped, notice: nil, isPreparingRestart: false, managed: nil)
    /// Выход запрошен командой Quit, а не системой (R-21).
    private var quitRequestedByUser = false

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

    /// Собирает историю 1: настройки, супервизор, значок с меню, восстановление управления.
    /// Каталог приложения и хранилище настроек передаются параметрами: тест
    /// обхода состояния (R-19) собирает ту же композицию во временном каталоге.
    package func assemble(directory: AppDirectory, store: any SettingsStore) {
        settingsStore = store
        // До истории 3 хранилища логов нет: записи приложения отбрасываются.
        let supervisor = SystemSupervisor.make(
            directory: directory, settings: store, logStore: DiscardingLogStore(),
            onChange: { [weak self] status in
                // Супервизор публикует состояние из своего исполнителя; интерфейс — в главном потоке.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.statusChanged(status) }
                }
            })
        self.supervisor = supervisor
        statusItem = StatusItemController(
            actions: .init(
                start: { Task { _ = await supervisor.start() } }, stop: { Task { _ = await supervisor.stop() } },
                restart: { Task { _ = await supervisor.restart() } }, settings: { [weak self] in self?.showSettings() },
                quit: { [weak self] in self?.quit() }))
        refreshMenu()
        #if WPM_TEST_BUILD
        installTestBuildAids(directory: directory, supervisor: supervisor)
        #else
        // Восстановление управления при запуске приложения (FR-013).
        Task { await supervisor.recover() }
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

    private func statusChanged(_ status: SupervisorStatus) {
        self.status = status
        refreshMenu()
    }

    /// Передаёт состояние в меню и значок.
    private func refreshMenu() {
        let settings = settingsStore.map(Settings.load(from:))
        let model = MenuModel(status: status, hasPaths: settings?.binaryPath != nil && settings?.configPath != nil)
        statusItem?.apply(model)
        #if WPM_TEST_BUILD
        print("Status: \(model.statusLine)" + (model.noticeLine.map { " | \($0)" } ?? "") + (model.hintLine.map { " | \($0)" } ?? ""))
        fflush(stdout)
        #endif
    }

    private func showSettings() {
        guard let settingsStore else { return }
        if settingsWindow == nil {
            // Изменение путей не влияет на работающий процесс; меняется только доступность Start.
            settingsWindow = SettingsWindowController(store: settingsStore) { [weak self] in self?.refreshMenu() }
        }
        settingsWindow?.show()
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
        Task {
            await supervisor.recover()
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
