import Darwin
import Foundation
import WireproxyCore

/// Сигналы собственным процессам теста — только по audit token, тем же
/// способом, что у супервизора (R-08): ядро сверяет версию PID, поэтому
/// процесс, получивший тот же PID после завершения тестового, сигнала не
/// получит. Токен фиксируется при запуске; запасного сигнала по PID нет.
///
/// Уборка, которую не удалось подтвердить, сообщается через `report`: тест с
/// таким сообщением не засчитывается. Ошибка чтения сведений о процессе
/// завершением не считается.
///
/// Инспектор и отправитель задаются тестами: TestSupport зависит только от
/// портов ядра (`ProcessInspector`, `SignalSender`).
public struct TestProcessSignals: Sendable {
    /// Токен процесса получить не удалось: тест не засчитывается.
    public struct MissingToken: Error, CustomStringConvertible {
        public let pid: Int32
        public init(pid: Int32) { self.pid = pid }
        public var description: String { "no audit token for test process \(pid)" }
    }

    /// Итог уборки.
    public enum Cleanup: Sendable, Equatable {
        /// Экземпляра нет: подтверждено.
        case confirmed
        /// Не подтверждено: причина.
        case unconfirmed(String)
    }

    public let inspector: any ProcessInspector
    public let sender: any SignalSender
    /// Куда сообщается неподтверждённая уборка.
    public let report: @Sendable (String) -> Void

    public init(inspector: any ProcessInspector, sender: any SignalSender, report: @escaping @Sendable (String) -> Void = { _ in }) {
        self.inspector = inspector
        self.sender = sender
        self.report = report
    }

    /// Токен только что запущенного процесса теста.
    public func token(_ pid: Int32) throws -> ProcessToken {
        guard case .success(let token) = inspector.token(forPID: pid) else { throw MissingToken(pid: pid) }
        return token
    }

    @discardableResult
    public func send(_ signal: ProcessSignal, to token: ProcessToken) -> SignalOutcome {
        sender.send(signal, to: token)
    }

    /// Завершает экземпляр `SIGKILL` по токену и ждёт, пока его не станет, —
    /// не дольше `timeout`. Экземпляра уже нет — сигнала нет и ожидания нет.
    @discardableResult
    public func terminate(_ token: ProcessToken, timeout: TimeInterval = 5) -> Cleanup {
        switch sender.send(.kill, to: token) {
        case .delivered:
            guard awaitGone(token, timeout: timeout) else {
                return unconfirmed("test process \(token.pid) is still present \(timeout) s after SIGKILL by audit token")
            }
            return .confirmed
        case .noSuchProcess:
            return .confirmed
        case .failed(let code):
            return unconfirmed("SIGKILL by audit token to test process \(token.pid) failed: \(code.map(String.init) ?? "unknown")")
        }
    }

    /// Завершает все экземпляры, запущенные из `path` — исполняемого файла
    /// копии заглушки во временном каталоге теста. Нужен для процессов, которые
    /// запустил проверяемый код, а не сам тест. Экземпляр подтверждается путём
    /// исполняемого файла и токеном до и после чтения сведений; сигнал — по
    /// этому токену. Не подтверждён — сигнала нет.
    @discardableResult
    public func terminateAll(startedFrom path: String) -> Cleanup {
        guard case .success(let pids) = inspector.processIDs(executablePath: path) else {
            return unconfirmed("processes started from \(path) cannot be listed")
        }
        var result = Cleanup.confirmed
        for pid in pids {
            // Кандидат пропускается, только если подтверждено, что он не наш:
            // процесса нет, он другого пользователя, другой файл либо другой
            // экземпляр. Ошибка чтения сведений — уборка не подтверждена.
            let token: ProcessToken
            switch inspector.token(forPID: pid) {
            case .success(let value): token = value
            case .failure(.noSuchProcess), .failure(.otherUser): continue
            case .failure(let failure):
                result = unconfirmed("the audit token of candidate \(pid) cannot be read: \(failure)")
                continue
            }
            switch inspector.traits(forPID: pid) {
            case .success(let traits) where traits.executablePath != path: continue
            case .success: break
            case .failure(.noSuchProcess), .failure(.otherUser): continue
            case .failure(let failure):
                result = unconfirmed("the details of candidate \(pid) cannot be read: \(failure)")
                continue
            }
            switch inspector.token(forPID: pid) {
            case .success(let again) where again == token: break
            case .success, .failure(.noSuchProcess), .failure(.otherUser): continue
            case .failure(let failure):
                result = unconfirmed("the audit token of candidate \(pid) cannot be read again: \(failure)")
                continue
            }
            if case .unconfirmed(let reason) = terminate(token) { result = .unconfirmed(reason) }
        }
        return result
    }

    private func unconfirmed(_ reason: String) -> Cleanup {
        report("cleanup not confirmed: \(reason)")
        return .unconfirmed(reason)
    }

    /// Ждёт, пока экземпляра не станет: по этому PID нет процесса либо другой экземпляр.
    @discardableResult
    public func awaitGone(_ token: ProcessToken, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isGone(token) { return true }
            usleep(5000)
        }
        return isGone(token)
    }

    /// Экземпляра нет — подтверждено: процесса с этим PID нет, это зомби либо
    /// другой экземпляр. Ошибка чтения сведений подтверждением не считается.
    public func isGone(_ token: ProcessToken) -> Bool {
        switch inspector.token(forPID: token.pid) {
        case .success(let current) where current != token: return true
        case .success: return !FakeWireproxyInstallation.processExists(token.pid)
        // Процесс другого пользователя — заведомо не собственный процесс теста.
        case .failure(.noSuchProcess), .failure(.otherUser): return true
        case .failure: return false
        }
    }
}
