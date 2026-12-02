/// Модель меню значка (contracts/ui.md): что показано и какие команды доступны.
public struct MenuModel: Sendable, Equatable {
    /// Доступность команд по таблице «Доступность команд».
    public struct Commands: Sendable, Equatable {
        public var start = false
        public var stop = false
        public var restart = false
        public var checkNow = false
        public var viewLogs = true
        public var settings = true
        public var quit = true
    }

    /// Предложение открыть настройки, пока пути не заданы.
    public static let settingsHint = "Choose the wireproxy binary and configuration file in Settings…"

    /// Строка состояния процесса.
    public var statusLine: String
    /// Ошибка операции: показывается отдельно от состояния.
    public var noticeLine: String?
    public var hintLine: String?
    public var commands: Commands
    public var icon: IconState

    /// `hasPaths` — заданы ли в настройках исполняемый файл и конфигурация;
    /// `proxies` — состояния соединения прокси работающего процесса.
    public init(status: SupervisorStatus, hasPaths: Bool, proxies: [ConnectivityState] = []) {
        statusLine = "Process: \(status.process.label)"
        // Тексты сообщений — только из каталога (R-26).
        noticeLine = status.notice.map { MessageCatalogue.text(for: $0.message) }
        icon = IconState(process: status.process, proxies: proxies)

        var commands = Commands()
        // Во время подготовки перезапуска надпись остаётся `Running`, но команды недоступны (FR-011).
        let isStable = !status.isPreparingRestart
        let canStart = status.process == .stopped || status.process.isFailed
        commands.start = isStable && canStart && hasPaths
        commands.stop = isStable && status.process == .running
        commands.restart = commands.stop
        commands.checkNow = commands.stop && proxies.contains(where: \.isCheckable)
        self.commands = commands
        // Пока пути не заданы, Start недоступна, а меню предлагает открыть настройки.
        hintLine = canStart && !hasPaths ? Self.settingsHint : nil
    }
}

extension IconState {
    /// Символ SF Symbols значка (contracts/ui.md).
    public var symbolName: String {
        switch self {
        case .stopped: "circle"
        case .checking: "circle.dotted"
        case .available: "checkmark.circle.fill"
        case .unavailable: "exclamationmark.triangle.fill"
        case .checkUnavailable: "questionmark.circle"
        case .failed: "xmark.octagon.fill"
        }
    }

    /// Описание значка для VoiceOver (contracts/ui.md).
    public var accessibilityDescription: String {
        switch self {
        case .stopped: "Wireproxy stopped"
        case .checking: "Wireproxy running, checking connection"
        case .available: "Wireproxy running, connection available"
        case .unavailable: "Wireproxy running, connection unavailable"
        case .checkUnavailable: "Wireproxy running, connection check unavailable"
        case .failed: "Wireproxy failed"
        }
    }
}
