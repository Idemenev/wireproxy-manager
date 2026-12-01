/// Экземпляр процесса, принадлежность которого подтверждена.
public struct OwnedProcess: Sendable, Equatable {
    /// Токен шага 1: единственный способ адресовать сигнал.
    public var token: ProcessToken
    public var traits: ProcessTraits

    public init(token: ProcessToken, traits: ProcessTraits) {
        self.token = token
        self.traits = traits
    }
}

/// Итог проверки принадлежности (data-model.md `OwnershipCheck`, R-08).
public enum OwnershipCheck: Sendable, Equatable {
    /// Свой: сигналы разрешены только по токену.
    case own(OwnedProcess)
    /// Отсутствует: запись удаляется, новый запуск разрешён.
    case absent
    /// Сведения недоступны: запись сохраняется, сигналов нет, запуск отклоняется.
    case unavailable
    /// Неоднозначно: запись сохраняется, сигналов нет, запуск отклоняется.
    case ambiguous
}

/// Последовательность «токен — признаки — повторный токен» (R-08).
public struct OwnershipVerifier: Sendable {
    /// Переменная окружения процесса с маркером экземпляра.
    public static let markerVariable = "WIREPROXY_MANAGER_TOKEN"

    private let inspector: any ProcessInspector
    private let currentUserID: UInt32

    public init(inspector: any ProcessInspector, currentUserID: UInt32) {
        self.inspector = inspector
        self.currentUserID = currentUserID
    }

    public func check(_ record: InstanceRecord) -> OwnershipCheck {
        // PID и версия PID имеют смысл только в пределах одной загрузки системы.
        guard let session = inspector.bootSessionUUID() else { return .unavailable }
        guard session == record.bootSessionUUID else { return .absent }

        if let pid = record.pid {
            switch examine(pid: pid, record: record) {
            case .own(let process): return .own(process)
            case .gone, .notOurs: return .absent
            case .unavailable: return .unavailable
            case .contradicting: return .ambiguous
            }
        }

        // Запись `launching` не содержит PID: кандидаты — процессы пользователя,
        // запущенные из того же исполняемого файла.
        guard case .success(let candidates) = inspector.processIDs(executablePath: record.executablePath) else {
            return .unavailable
        }
        var owned: [OwnedProcess] = []
        var unavailable = false
        var contradicting = false
        for pid in candidates {
            switch examine(pid: pid, record: record) {
            case .own(let process): owned.append(process)
            case .gone, .notOurs: break
            case .unavailable: unavailable = true
            case .contradicting: contradicting = true
            }
        }
        // «Отсутствует» — только если обойдены все кандидаты.
        if unavailable { return .unavailable }
        if contradicting || owned.count > 1 { return .ambiguous }
        return owned.first.map(OwnershipCheck.own) ?? .absent
    }

    private enum Examination {
        case own(OwnedProcess)
        /// Процесса нет, он у другого пользователя либо версия PID иная.
        case gone
        /// Кандидат без маркера: посторонний экземпляр той же программы.
        case notOurs
        case unavailable
        case contradicting
    }

    private func examine(pid: Int32, record: InstanceRecord, isRetry: Bool = false) -> Examination {
        // Шаг 1: токен.
        let token: ProcessToken
        switch inspector.token(forPID: pid) {
        case .success(let value): token = value
        case .failure(.unavailable): return .unavailable
        case .failure: return .gone
        }
        if let recorded = record.pidVersion, token.pidVersion != recorded { return .gone }

        // Шаг 2: признаки.
        let traits: ProcessTraits
        switch inspector.traits(forPID: pid) {
        case .success(let value): traits = value
        case .failure(.unavailable): return .unavailable
        case .failure: return .gone
        }

        // Шаг 3: повторный токен. Совпадение означает, что признаки шага 2
        // относятся именно к этому экземпляру.
        switch inspector.token(forPID: pid) {
        case .success(let second):
            guard second == token else {
                return isRetry ? .unavailable : examine(pid: pid, record: record, isRetry: true)
            }
        case .failure(.unavailable): return .unavailable
        case .failure: return .gone
        }

        guard traits.userID == currentUserID else { return .gone }
        let markerMatches = traits.environment[Self.markerVariable] == record.launchMarker
        let pathMatches = traits.executablePath == record.executablePath
        let startMatches = record.processStartTime.map { $0 == traits.startTime } ?? true
        if markerMatches, pathMatches, startMatches {
            return .own(OwnedProcess(token: token, traits: traits))
        }
        if record.pid == nil, !markerMatches { return .notOurs }
        return .contradicting
    }
}
