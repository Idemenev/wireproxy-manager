import Foundation

/// Итог последнего замера экземпляра.
public enum MetricsReading: Sendable, Equatable {
    /// Актуальные значения.
    case values(ProcessMetrics)
    /// Замер не удался: прежние значения как текущие не показываются.
    case unavailable
    /// Принадлежность процесса больше не подтверждается: строки показателей нет.
    case notOwned
}

/// Показатели экземпляра процесса: маркер запуска и итог последнего замера.
public struct MetricsSnapshot: Sendable, Equatable {
    public var instance: String
    public var reading: MetricsReading

    public init(instance: String, reading: MetricsReading) {
        self.instance = instance
        self.reading = reading
    }

    /// Значения, если они актуальны.
    public var metrics: ProcessMetrics? {
        if case .values(let metrics) = reading { metrics } else { nil }
    }
}

/// Сбор показателей процесса только при открытом меню (R-13; FR-030 — FR-032,
/// FR-046; data-model.md, «Показатели процесса»). При открытии меню — замер
/// сразу и второй через 1 секунду: первое значение показано через секунду;
/// далее — замер через 5 секунд после фактического времени предыдущего
/// успешного замера. Пока первого значения нет, неудачный замер повторяется
/// через секунду. При закрытии меню таймер снимается, замеры и значения
/// удаляются: пока меню закрыто, работы нет.
///
/// Показатели — только у работающего процесса с подтверждённой
/// принадлежностью. Каждый замер обрамлён сравнением audit token процесса по
/// PID с токеном экземпляра под управлением — тем же способом, каким
/// супервизор адресует сигналы (R-08): другая версия PID (в том числе после
/// `exec`) или отсутствие процесса — принадлежность потеряна, строка
/// показателей скрывается, замеры и исходный замер удаляются. Неудачный
/// замер сбрасывает показанные значения: как текущие они не показываются.
/// Если при этом принадлежность подтверждена, исходный замер сохраняется, и
/// следующее значение считается от него.
///
/// Интерфейс узнаёт об изменении через `deliver` — после выхода из текущего
/// вызова, в том числе из `menuWillOpen`, где менять состав меню нельзя, — и
/// получает текущее значение, а не то, что было при изменении: после
/// закрытия меню устаревший итог не публикуется.
///
/// Таймер срабатывает в очереди часов; `deliver` переносит обработку в главный
/// поток в общих режимах цикла событий — так обновления приходят и пока меню
/// открыто (R-13).
@MainActor
public final class MetricsSession {
    public static let firstInterval: Duration = .seconds(1)
    public static let period: Duration = .seconds(5)

    /// Экземпляр, показатели которого собираются.
    struct Target: Equatable {
        var pid: Int32
        var marker: String
        var token: ProcessToken
        var startedAt: Date
    }

    /// Итог одного замера.
    enum Reading {
        case sample(MetricsSample)
        /// Замер не удался; `confirmed` — принадлежность при этом подтверждена.
        case unavailable(confirmed: Bool)
        case notOwned
    }

    private let reader: any MetricsReader
    private let inspector: any ProcessInspector
    private let clock: any AppClock
    private let deliver: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let onChange: @MainActor (MetricsSnapshot?) -> Void

    /// Меню открыто.
    private var isOpen = false
    private var target: Target?
    /// Предыдущий успешный замер: от него считается следующий интервал.
    private var previous: MetricsSample?
    /// Итог последнего замера экземпляра; `nil` — первого значения ещё нет.
    public private(set) var snapshot: MetricsSnapshot?
    /// Таймер следующего замера и его срок.
    private var timer: (any ClockTimer)?
    private var deadline: MonotonicInstant?

    public init(
        reader: any MetricsReader, inspector: any ProcessInspector, clock: any AppClock,
        deliver: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void, onChange: @escaping @MainActor (MetricsSnapshot?) -> Void
    ) {
        self.reader = reader
        self.inspector = inspector
        self.clock = clock
        self.deliver = deliver
        self.onChange = onChange
    }

    /// Меню открыто: сбор начинается заново, прежних значений нет (FR-046).
    public func menuOpened(_ status: SupervisorStatus) {
        isOpen = true
        begin(Self.target(of: status))
    }

    /// Меню закрыто: сбор прекращается, замеры и значения удаляются (FR-031).
    public func menuClosed() {
        isOpen = false
        begin(nil)
    }

    /// Состояние процесса изменилось, пока меню открыто: другой экземпляр —
    /// сбор заново; процесс не работает — значения убраны (FR-032).
    public func statusChanged(_ status: SupervisorStatus) {
        guard isOpen else { return }
        let next = Self.target(of: status)
        guard next != target else { return }
        begin(next)
    }

    static func target(of status: SupervisorStatus) -> Target? {
        guard status.process == .running, let managed = status.managed, let token = managed.token else { return nil }
        return Target(pid: token.pid, marker: managed.identity.launchMarker, token: token, startedAt: managed.startedAt)
    }

    private func begin(_ next: Target?) {
        timer?.cancel()
        timer = nil
        deadline = nil
        previous = nil
        target = next
        publish(nil)
        guard next != nil else { return }
        measure()
    }

    /// Срок замера. Устаревший срок — таймер отменён раньше доставки — пропускается.
    private func fire(at due: MonotonicInstant) {
        guard isOpen, target != nil, deadline == due else { return }
        deadline = nil
        measure()
    }

    /// Замер и следующий срок. Интервал отсчитывается от фактического времени
    /// замера и не сокращается ради задержки доставки.
    private func measure() {
        guard let target else { return }
        switch read(target) {
        case .notOwned:
            previous = nil
            publish(MetricsSnapshot(instance: target.marker, reading: .notOwned))
        case .unavailable(let confirmed):
            // Исходный замер остаётся, только если под PID подтверждённо тот же экземпляр.
            if !confirmed { previous = nil }
            // Пока первого значения нет — повтор через секунду; затем — обычный период.
            let retry = snapshot == nil ? Self.firstInterval : Self.period
            if snapshot != nil { publish(MetricsSnapshot(instance: target.marker, reading: .unavailable)) }
            schedule(at: clock.now().advanced(by: retry))
        case .sample(let current):
            defer { previous = current }
            guard let previous,
                let metrics = MetricsCalculator.metrics(from: previous, to: current, startedAt: target.startedAt, now: clock.wallTime())
            else {
                schedule(at: current.at.advanced(by: Self.firstInterval))
                return
            }
            publish(MetricsSnapshot(instance: target.marker, reading: .values(metrics)))
            schedule(at: current.at.advanced(by: Self.period))
        }
    }

    /// Замер, обрамлённый проверкой токена процесса по PID до и после чтения.
    private func read(_ target: Target) -> Reading {
        if let lost = ownership(target) { return lost }
        guard let usage = reader.usage(ofPID: target.pid) else { return ownership(target) ?? .unavailable(confirmed: true) }
        let at = clock.now()
        if let lost = ownership(target) { return lost }
        return .sample(MetricsSample(usage: usage, at: at))
    }

    /// `nil` — под PID тот же экземпляр; иначе итог: принадлежность потеряна
    /// либо сведения временно недоступны.
    private func ownership(_ target: Target) -> Reading? {
        switch inspector.token(forPID: target.pid) {
        case .success(let token): token == target.token ? nil : .notOwned
        case .failure(.noSuchProcess), .failure(.otherUser): .notOwned
        case .failure(.unavailable): .unavailable(confirmed: false)
        }
    }

    private func schedule(at next: MonotonicInstant) {
        deadline = next
        timer = clock.schedule(at: next) { [weak self, deliver] in
            deliver { [weak self] in
                MainActor.assumeIsolated { self?.fire(at: next) }
            }
        }
    }

    private func publish(_ next: MetricsSnapshot?) {
        guard next != snapshot else { return }
        snapshot = next
        deliver { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onChange(self.snapshot)
            }
        }
    }
}
