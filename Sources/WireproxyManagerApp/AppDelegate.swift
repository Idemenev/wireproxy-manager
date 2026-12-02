import AppKit

/// Делегат приложения: политика активации, запуск композиции и завершение (R-21).
/// Корневой объект состояния приложения: с него начинается обход описи (R-19),
/// поэтому тип виден тестам пакета.
@MainActor
package final class AppDelegate: NSObject, NSApplicationDelegate {
    private let composition = Composition()

    package func applicationWillFinishLaunching(_ notification: Notification) {
        // Значка в Dock нет никогда, в том числе при открытых окнах (R-02, FR-002).
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    package func applicationDidFinishLaunching(_ notification: Notification) {
        composition.start()
    }

    /// Решение о завершении откладывается: сначала супервизор останавливает
    /// процесс. Выход по команде пользователя отменяется, если остановка не
    /// удалась (FR-012); завершение по инициативе системы получает согласие
    /// независимо от результата (FR-059).
    package func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        composition.terminationReply { allowed in
            sender.reply(toApplicationShouldTerminate: allowed)
        }
    }
}
