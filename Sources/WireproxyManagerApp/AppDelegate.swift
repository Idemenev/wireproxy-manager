import AppKit

/// Делегат приложения: политика активации и запуск композиции.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let composition = Composition()

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Значка в Dock нет никогда, в том числе при открытых окнах (R-02, FR-002).
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        composition.start()
    }
}
