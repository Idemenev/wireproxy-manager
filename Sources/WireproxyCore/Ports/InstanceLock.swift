/// Три исхода получения блокировки единственного экземпляра (R-09).
public enum InstanceLockOutcome: Sendable, Equatable {
    case acquired
    /// Блокировку удерживает другой экземпляр приложения.
    case busy
    /// Файл нельзя создать или открыть либо система вернула иную ошибку.
    case systemError(code: Int32?)
}

/// Порт блокировки единственного экземпляра. Попытка одна: повторов, другого
/// способа блокировки и пересоздания файла нет (R-09).
public protocol InstanceLock: Sendable {
    func acquire() -> InstanceLockOutcome
}
