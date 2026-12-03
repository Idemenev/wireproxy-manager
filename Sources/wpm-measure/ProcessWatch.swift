import Darwin
import Foundation
import WireproxyCore
import WireproxySystem

/// Состояние и сигналы одного экземпляра процесса для замеров (P1.1, R-08).
/// Экземпляр задаётся audit token: сведения о процессе с тем же PID, но иной
/// версией PID относятся к другому экземпляру, и сигнал ему ядро не доставит.
package enum ProcessWatch {
    package enum State: Sendable, Equatable {
        case running
        case stopped
        /// Экземпляра нет: процесс завершился, под этим PID другой экземпляр либо сведения недоступны.
        case gone
    }

    package enum Delivery: Sendable, Equatable {
        case delivered
        case gone
        case failed(Int32)
    }

    /// Монотонное время: та же шкала, что у отметок `wpm-measure icon`.
    package static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    /// Состояние экземпляра: сведения по PID засчитываются, только если после
    /// их чтения токен по этому PID тот же.
    package static func state(of token: ProcessToken) -> State {
        guard let info = bsdInfo(token.pid) else { return .gone }
        guard case .success(let current) = SystemProcessInspector().token(forPID: token.pid), current == token else { return .gone }
        return info.pbi_status == UInt32(SSTOP) ? .stopped : .running
    }

    /// Сигнал экземпляру по audit token — тот же вызов ядра, что у
    /// `AuditTokenSignalSender` приложения; сигнал по PID не используется.
    package static func send(_ signal: Int32, to token: ProcessToken) -> Delivery {
        guard token.words.count == 8 else { return .failed(EINVAL) }
        let words = token.words
        var audit = audit_token_t(val: (words[0], words[1], words[2], words[3], words[4], words[5], words[6], words[7]))
        errno = 0
        let result = proc_signal_with_audittoken(&audit, signal)
        if result == 0 { return .delivered }
        let code = result > 0 ? result : errno
        return code == ESRCH ? .gone : .failed(code)
    }

    /// Ждёт состояния не дольше `timeout`; возвращает момент, когда оно наблюдалось.
    package static func awaitState(_ wanted: State, of token: ProcessToken, timeout: UInt64) -> (state: State, at: UInt64) {
        let deadline = now() + timeout
        while true {
            let state = state(of: token)
            let moment = now()
            if state == wanted || state == .gone || moment >= deadline { return (state, moment) }
            usleep(2000)
        }
    }

    /// Токен и время старта процесса: по ним сравнивается экземпляр до и после наблюдения.
    package static func identity(pid: Int32) -> (token: ProcessToken, start: ProcessStartTime)? {
        guard case .success(let token) = SystemProcessInspector().token(forPID: pid), let info = bsdInfo(pid) else { return nil }
        guard case .success(let again) = SystemProcessInspector().token(forPID: pid), again == token else { return nil }
        return (token, ProcessStartTime(seconds: Int64(info.pbi_start_tvsec), microseconds: Int32(info.pbi_start_tvusec)))
    }
}
