import Foundation

/// Модель меню значка (contracts/ui.md): что показано и какие команды доступны.
public struct MenuModel: Sendable, Equatable {
    /// Строка прокси: адрес, состояние соединения и время последней проверки;
    /// под ней — причина неудачи либо пояснение (FR-023, FR-024, FR-073).
    public struct ProxyLine: Sendable, Equatable {
        public var text: String
        public var detail: String?

        public init(text: String, detail: String?) {
            self.text = text
            self.detail = detail
        }
    }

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

    /// Строка состояния соединения, когда проверять нечего: процесс не работает (US2-5).
    public static let notCheckedLine = "Connection: Not checked"
    /// Пояснение под прокси в состоянии `Check unavailable` (FR-073).
    public static let checkUnavailableExplanation = MessageCatalogue.text(for: .proxyCredentialsNotRecovered(nil))

    /// Предложение открыть настройки, пока пути не заданы.
    public static let settingsHint = "Choose the wireproxy binary and configuration file in Settings…"

    /// Строка состояния процесса.
    public var statusLine: String
    /// Ошибка операции: показывается отдельно от состояния.
    public var noticeLine: String?
    public var hintLine: String?
    /// Строки прокси работающего процесса.
    public var proxyLines: [ProxyLine] = []
    public var commands: Commands
    public var icon: IconState

    /// `hasPaths` — заданы ли в настройках исполняемый файл и конфигурация;
    /// `connectivity` — состояния соединения, опубликованные планировщиком;
    /// `timeZone` — пояс, в котором показано время последней проверки.
    public init(
        status: SupervisorStatus, hasPaths: Bool, connectivity: ConnectivitySnapshot = ConnectivitySnapshot(), timeZone: TimeZone = .current
    ) {
        // Строки, значок и доступность Check Now — об одном и том же экземпляре (FR-023).
        let proxies = Self.proxies(of: status, in: connectivity)
        statusLine = "Process: \(status.process.label)"
        // Тексты сообщений — только из каталога (R-26).
        noticeLine = status.notice.map { MessageCatalogue.text(for: $0.message) }
        icon = IconState(process: status.process, proxies: proxies.map(\.state))
        proxyLines = proxies.isEmpty ? [ProxyLine(text: Self.notCheckedLine, detail: nil)] : proxies.map { Self.line(for: $0, timeZone) }

        var commands = Commands()
        // Во время подготовки перезапуска надпись остаётся `Running`, но команды недоступны (FR-011).
        let isStable = !status.isPreparingRestart
        let canStart = status.process == .stopped || status.process.isFailed
        commands.start = isStable && canStart && hasPaths
        commands.stop = isStable && status.process == .running
        commands.restart = commands.stop
        commands.checkNow = commands.stop && proxies.contains { $0.state.isCheckable }
        self.commands = commands
        // Пока пути не заданы, Start недоступна, а меню предлагает открыть настройки.
        hintLine = canStart && !hasPaths ? Self.settingsHint : nil
    }
}

extension MenuModel {
    /// Состояния соединения текущего экземпляра. Состояние процесса и
    /// состояния соединения приходят интерфейсу порознь: пока планировщик не
    /// опубликовал состояния этого экземпляра, показываются начальные —
    /// по его же прокси; состояния прежнего экземпляра и состояния процесса,
    /// который не работает, не показываются.
    static func proxies(of status: SupervisorStatus, in connectivity: ConnectivitySnapshot) -> [ProxyConnectivity] {
        guard status.process == .running else { return [] }
        guard connectivity.instance != status.managed?.identity.launchMarker else { return connectivity.proxies }
        return (status.managed?.proxies ?? []).map { ProxyConnectivity(initial: $0) }
    }

    /// Строка одного прокси: фактический адрес рабочей конфигурации, состояние
    /// и время последней проверки (FR-024, FR-067).
    static func line(for proxy: ProxyConnectivity, _ timeZone: TimeZone) -> ProxyLine {
        let kind = proxy.kind == .http ? "HTTP" : "SOCKS5"
        let host = proxy.host.contains(":") ? "[\(proxy.host)]" : proxy.host
        var text = "\(kind) \(host):\(proxy.port)  \(proxy.state.label)"
        var detail: String?
        switch proxy.state {
        case .available(let at):
            text += " · \(time(at, timeZone))"
        case .unavailable(let reason, let at):
            text += " · \(time(at, timeZone))"
            detail = MessageCatalogue.text(for: reason)
        case .checkUnavailable:
            // Проверка не выполнялась: ни времени, ни причины.
            detail = checkUnavailableExplanation
        case .notChecked, .checking:
            break
        }
        return ProxyLine(text: text, detail: detail)
    }

    /// Часы и минуты в заданном поясе.
    static func time(_ date: Date, _ timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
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
