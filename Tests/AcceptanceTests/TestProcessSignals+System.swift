import Testing
import TestSupport
import WireproxySystem

extension TestProcessSignals {
    /// Сигналы собственным процессам теста по audit token (R-08); неподтверждённая
    /// уборка записывается как ошибка теста — такой тест не засчитывается.
    static let system = TestProcessSignals(
        inspector: SystemProcessInspector(), sender: AuditTokenSignalSender(), report: { Issue.record(Comment(rawValue: $0)) })
}
