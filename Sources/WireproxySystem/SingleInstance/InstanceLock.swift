import Foundation
import Synchronization
import WireproxyCore

/// Блокировка единственного экземпляра на файле `instance.lock` (R-09):
/// исключительная, неблокирующая, одна попытка. Блокировку снимает ядро при
/// любом завершении процесса.
public final class FileInstanceLock: InstanceLock {
    /// Операция открытия файла блокировки; подменяется в тесте системной ошибки.
    public typealias OpenLockFile = @Sendable (AppDirectory) -> Result<Int32, AppDirectoryFailure>

    private let directory: AppDirectory
    private let openLockFile: OpenLockFile
    /// Дескриптор удерживаемой блокировки.
    private let descriptor = Mutex<Int32?>(nil)

    public init(
        directory: AppDirectory,
        openLockFile: @escaping OpenLockFile = { $0.openFile(named: "instance.lock") }
    ) {
        self.directory = directory
        self.openLockFile = openLockFile
    }

    /// Блокировка для запуска приложения: каталог приложения создаётся в той же
    /// операции, что и открытие файла блокировки, поэтому его ошибка — тоже
    /// системная ошибка проверки единственности (R-09).
    public static func forApplication(directory: AppDirectory) -> FileInstanceLock {
        FileInstanceLock(directory: directory) { directory in
            do throws(AppDirectoryFailure) {
                try directory.prepare()
            } catch {
                return .failure(error)
            }
            return directory.openFile(named: "instance.lock")
        }
    }

    deinit {
        if let held = descriptor.withLock({ $0 }) {
            close(held)
        }
    }

    public func acquire() -> InstanceLockOutcome {
        let opened: Int32
        switch openLockFile(directory) {
        case .success(let value): opened = value
        case .failure(let failure): return .systemError(code: failure.systemErrorCode)
        }
        guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
            // «Блокировка уже удерживается» — занята; любая другая ошибка — системная (R-09).
            let code = errno
            close(opened)
            return code == EWOULDBLOCK ? .busy : .systemError(code: code)
        }
        descriptor.withLock { $0 = opened }
        return .acquired
    }
}

extension FileInstanceLock: StoredStateReporting {
    /// Дескриптор удерживаемой блокировки (R-19): одно значение.
    public var storedState: [(name: String, value: Any)] {
        [("descriptor", descriptor.withLock { $0 } as Any)]
    }
}
