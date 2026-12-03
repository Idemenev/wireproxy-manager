import Foundation

/// Метка поколения проверок: непрозрачное значение текущих условий проверки
/// (data-model.md `CheckRun.generation`). Заменяется новой при остановке,
/// перезапуске, смене адреса проверки и выходе из сна. Не счётчик: числа
/// событий не хранит (R-19).
public struct CheckGeneration: Sendable, Equatable {
    private let value = UUID()

    public init() {}
}

/// Чем вызвана проверка (data-model.md `CheckRun.trigger`).
public enum CheckTrigger: Sendable, Equatable {
    case startup
    case periodic
    case manual
    case wake
    case addressChange
    case adoption
}

/// Проверка соединения: один запуск по всем проверяемым прокси
/// (data-model.md `CheckRun`). Одновременно существует не более одной.
public struct CheckRun: Sendable, Equatable {
    /// Срок одной проверки (FR-026).
    public static let timeLimit: Duration = .seconds(5)

    /// Метка поколения на момент начала: результат с прежней меткой отбрасывается (FR-069).
    public let generation: CheckGeneration
    public let trigger: CheckTrigger
    /// К проверке присоединилась ручная команда (FR-068).
    public var manualJoined: Bool
    /// Начало плюс 5 секунд; задаётся один раз и не меняется (FR-026).
    public let deadline: MonotonicInstant
    /// Отличает эту проверку от прежней того же поколения, отменённой без результата.
    let marker: CheckGeneration

    public init(generation: CheckGeneration, trigger: CheckTrigger, startedAt: MonotonicInstant) {
        self.init(generation: generation, trigger: trigger, startedAt: startedAt, marker: CheckGeneration())
    }

    /// Проверка с маркером, под которым ей уже выдан допуск.
    init(generation: CheckGeneration, trigger: CheckTrigger, startedAt: MonotonicInstant, marker: CheckGeneration) {
        self.generation = generation
        self.trigger = trigger
        self.marker = marker
        manualJoined = trigger == .manual
        deadline = startedAt.advanced(by: Self.timeLimit)
    }
}

/// Период работы процесса: непрозрачная метка, которую связь супервизора с
/// планировщиком заменяет при каждом входе процесса в `Running` и при каждом
/// выходе из него. Не счётчик: числа событий не хранит (R-19). Супервизор и
/// планировщик сообщают интерфейсу состояния порознь; по метке интерфейс
/// узнаёт, относятся ли состояния соединения к текущему периоду.
public struct RunningPeriod: Sendable, Equatable {
    private let value = UUID()

    public init() {}
}

/// Состояния соединения вместе с экземпляром процесса и периодом его работы,
/// к которым они относятся (FR-023): интерфейс показывает их только для этого
/// экземпляра и только в этом периоде.
public struct ConnectivitySnapshot: Sendable, Equatable {
    /// Маркер запуска экземпляра; пусто, пока процесс не работает.
    public var instance: String?
    /// Период работы, в котором состояния опубликованы планировщиком.
    public var period: RunningPeriod?
    public var proxies: [ProxyConnectivity]

    public init(instance: String? = nil, period: RunningPeriod? = nil, proxies: [ProxyConnectivity] = []) {
        self.instance = instance
        self.period = period
        self.proxies = proxies
    }

    /// Состояния, которые интерфейс вправе хранить и показывать в периоде
    /// `period`: только опубликованные в нём же. Состояния иного периода
    /// отбрасываются: иначе после неудачной остановки, при возврате того же
    /// экземпляра, интерфейс снова показал бы результат, полученный до неё.
    public func kept(in period: RunningPeriod?) -> ConnectivitySnapshot {
        self.period == period ? self : ConnectivitySnapshot()
    }
}

/// Состояния соединения в интерфейсе (FR-023, FR-069). Состояние процесса с
/// периодом работы приходит от супервизора, снимки — от планировщика; каждый
/// поток упорядочен, но друг относительно друга они могут запоздать. Поэтому
/// последний снимок хранится как есть, а показан только снимок текущего
/// периода: запоздавший результат прежнего периода не показывается, а снимок
/// нового периода, пришедший раньше своего состояния процесса, не теряется.
public struct ShownConnectivity: Sendable, Equatable {
    /// Период работы по последнему состоянию процесса.
    public private(set) var period: RunningPeriod?
    /// Последний полученный снимок.
    public private(set) var received = ConnectivitySnapshot()

    public init() {}

    /// Пришло состояние процесса; снимок иного периода больше не хранится.
    public mutating func statusChanged(in period: RunningPeriod) {
        self.period = period
        received = received.kept(in: period)
    }

    public mutating func snapshotChanged(_ snapshot: ConnectivitySnapshot) {
        received = snapshot
    }

    /// Что показывать: снимок текущего периода либо ничего.
    public var snapshot: ConnectivitySnapshot { received.kept(in: period) }
}

/// Прокси работающего экземпляра и состояние его соединения (FR-023).
public struct ProxyConnectivity: Sendable, Equatable {
    public var kind: ProxyKind
    /// Фактический адрес рабочей конфигурации (FR-067).
    public var host: String
    public var port: UInt16
    public var state: ConnectivityState

    public init(kind: ProxyKind, host: String, port: UInt16, state: ConnectivityState) {
        self.kind = kind
        self.host = host
        self.port = port
        self.state = state
    }

    /// Состояние прокси работающего экземпляра до первого результата:
    /// `Checking…` либо, если учётные данные не восстановлены, `Check unavailable` (FR-023, FR-073).
    public init(initial endpoint: ProxyEndpoint) {
        self.init(
            kind: endpoint.kind, host: endpoint.host, port: endpoint.port,
            state: endpoint.credentials == .notRecovered ? .checkUnavailable : .checking)
    }
}
