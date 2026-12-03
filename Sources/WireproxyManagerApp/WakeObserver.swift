import AppKit

/// Уведомление системы о выходе из сна (FR-029): передаётся планировщику
/// проверок. Подписка живёт до конца работы приложения.
@MainActor
final class WakeObserver {
    private let subscription: any NSObjectProtocol

    init(onWake: @escaping @Sendable () -> Void) {
        subscription = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in onWake() }
    }
}
