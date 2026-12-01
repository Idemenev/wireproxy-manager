import Foundation
import WireproxyCore

/// Отправка сигналов по audit token экземпляра процесса (R-08).
///
/// Ядро доставляет сигнал, только если PID и версия PID токена совпадают с
/// живым процессом, поэтому сигнал не может попасть в другой экземпляр под тем
/// же PID. Сигнал по PID и сигнал 0 не используются.
public struct AuditTokenSignalSender: SignalSender {
    public init() {}

    public func send(_ signal: ProcessSignal, to token: ProcessToken) -> SignalOutcome {
        guard token.words.count == 8 else { return .failed(systemErrorCode: nil) }
        let words = token.words
        var audit = audit_token_t(
            val: (words[0], words[1], words[2], words[3], words[4], words[5], words[6], words[7]))
        let number: Int32 =
            switch signal {
            case .interrupt: SIGINT
            case .kill: SIGKILL
            }
        errno = 0
        let result = proc_signal_with_audittoken(&audit, number)
        if result == 0 { return .delivered }
        // Вызов возвращает код ошибки либо -1 с кодом в errno.
        let code = result > 0 ? result : errno
        return code == ESRCH ? .noSuchProcess : .failed(systemErrorCode: code)
    }
}
