import AppKit

// Точка входа Wireproxy Manager. Приложение живёт в строке меню (R-02).
let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
