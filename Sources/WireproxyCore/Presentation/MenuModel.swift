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

    /// Строка показателей: значения с единицами рядом со значками и подпись для VoiceOver.
    public struct MetricsLine: Sendable, Equatable {
        public var cpu: String
        public var memory: String
        public var uptime: String
        public var accessibilityLabel: String

        public init(cpu: String, memory: String, uptime: String, accessibilityLabel: String) {
            self.cpu = cpu
            self.memory = memory
            self.uptime = uptime
            self.accessibilityLabel = accessibilityLabel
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
    /// Строка показателей процесса; `nil` — строки нет (FR-032).
    public var metricsLine: MetricsLine?
    public var commands: Commands
    public var icon: IconState

    /// `hasPaths` — заданы ли в настройках исполняемый файл и конфигурация;
    /// `connectivity` — состояния соединения, опубликованные планировщиком;
    /// `timeZone` — пояс, в котором показано время последней проверки.
    public init(
        status: SupervisorStatus, hasPaths: Bool, connectivity: ConnectivitySnapshot = ConnectivitySnapshot(), timeZone: TimeZone = .current,
        metrics: MetricsSnapshot? = nil
    ) {
        // Строки, значок и доступность Check Now — об одном и том же экземпляре (FR-023).
        let proxies = Self.proxies(of: status, in: connectivity)
        statusLine = "Process: \(status.process.label)"
        // Тексты сообщений — только из каталога (R-26).
        noticeLine = status.notice.map { MessageCatalogue.text(for: $0.message) }
        icon = IconState(process: status.process, proxies: proxies.map(\.state))
        proxyLines = proxies.isEmpty ? [ProxyLine(text: Self.notCheckedLine, detail: nil)] : proxies.map { Self.line(for: $0, timeZone) }
        metricsLine = Self.metricsLine(status: status, metrics: metrics)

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

extension MenuModel {
    /// Значение, которого ещё нет: до первого замера после открытия меню.
    public static let missingValue = "—"

    /// Строка показателей: только у работающего процесса с подтверждённой
    /// принадлежностью (FR-032); принадлежность потеряна — строки нет.
    /// Значения — только актуальные значения этого экземпляра, иначе прочерки.
    static func metricsLine(status: SupervisorStatus, metrics: MetricsSnapshot?) -> MetricsLine? {
        guard status.process == .running, let managed = status.managed, managed.token != nil else { return nil }
        let own = metrics.flatMap { $0.instance == managed.identity.launchMarker ? $0 : nil }
        if own?.reading == .notOwned { return nil }
        let current = own?.metrics
        let cpu = current.map { String(format: "%.1f%%", $0.cpuPercent) } ?? missingValue
        let memory = current.map { String(format: "%.1f MB", Double($0.physicalFootprint) / 1_048_576) } ?? missingValue
        let uptime = current.map { duration($0.uptime) } ?? missingValue
        return MetricsLine(cpu: cpu, memory: memory, uptime: uptime, accessibilityLabel: "CPU \(cpu), Memory \(memory), Uptime \(uptime)")
    }

    /// Время работы с точностью до секунды: `45s`, `12m 05s`, `1h 12m 05s`.
    static func duration(_ interval: TimeInterval) -> String {
        let total = Int(max(0, interval).rounded(.down))
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        if hours > 0 { return String(format: "%dh %02dm %02ds", hours, minutes, seconds) }
        if minutes > 0 { return String(format: "%dm %02ds", minutes, seconds) }
        return "\(seconds)s"
    }
}

/// Вид значка в строке меню: логотип из ресурсов приложения либо символ
/// SF Symbols (specs/002-amnezia-icons/contracts/ui.md).
public enum IconGlyph: Sendable, Hashable {
    case logo
    case symbol(String)
}

extension IconState {
    /// Вид значка (specs/002-amnezia-icons/contracts/ui.md).
    public var glyph: IconGlyph {
        switch self {
        case .stopped, .available: .logo
        case .checking: .symbol("circle.dotted")
        case .unavailable: .symbol("exclamationmark.triangle.fill")
        case .checkUnavailable: .symbol("questionmark.circle")
        case .failed: .symbol("xmark.octagon.fill")
        }
    }

    /// Значок показывается приглушённым: только у остановленного процесса.
    public var isDimmed: Bool { self == .stopped }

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
