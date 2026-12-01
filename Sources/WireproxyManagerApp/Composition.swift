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

    /// Каталог приложения. Обычная сборка всегда использует штатный каталог:
    /// иначе вторую копию можно было бы запустить в обход блокировки
    /// единственного экземпляра (R-09).
    ///
    /// Подмена расположения есть только в явно выделенной тестовой сборке
    /// (`swift build -Xswiftc -DWPM_TEST_BUILD`): в ней переменная
    /// `WPM_APP_DIRECTORY` с полным путём задаёт каталог для изолированных
    /// проверок. В обычную сборку этот код не попадает.
    static func appDirectory() -> AppDirectory {
        #if WPM_TEST_BUILD
        if let path = ProcessInfo.processInfo.environment["WPM_APP_DIRECTORY"], path.hasPrefix("/") {
            return AppDirectory(url: URL(fileURLWithPath: path, isDirectory: true))
        }
        #endif
        return AppDirectory(url: AppDirectory.defaultURL())
    }

    func start() {
        // Блокировка берётся до создания значка и до любого обращения к записи
        // экземпляра и логам (R-09).
        let directory = Self.appDirectory()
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
