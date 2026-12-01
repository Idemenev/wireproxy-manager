import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Блокировка единственного экземпляра (R-09, FR-042): три исхода, одна попытка.
@Suite struct InstanceLockTests {
    static func preparedDirectory(in temporary: TemporaryDirectory) throws -> AppDirectory {
        let directory = AppDirectory(url: temporary.url.appendingPathComponent("WireproxyManager", isDirectory: true))
        try directory.prepare()
        return directory
    }

    @Test func lockIsAcquiredOnAnEmptyOwnerOnlyFile() throws {
        let temporary = try TemporaryDirectory()
        let directory = try Self.preparedDirectory(in: temporary)
        let lock = FileInstanceLock(directory: directory)

        #expect(lock.acquire() == .acquired)
        #expect(try TemporaryDirectory.permissions(of: directory.lockFileURL) == 0o600)
        #expect(try Data(contentsOf: directory.lockFileURL).isEmpty)
    }

    @Test func lockHeldThroughAnotherDescriptorIsBusy() throws {
        let temporary = try TemporaryDirectory()
        let directory = try Self.preparedDirectory(in: temporary)
        let first = FileInstanceLock(directory: directory)
        let second = FileInstanceLock(directory: directory)

        #expect(first.acquire() == .acquired)
        #expect(second.acquire() == .busy)
        // Отказ второй копии блокировку первой не снимает.
        #expect(FileInstanceLock(directory: directory).acquire() == .busy)
    }

    @Test func lockIsReleasedWithItsHolder() throws {
        let temporary = try TemporaryDirectory()
        let directory = try Self.preparedDirectory(in: temporary)
        do {
            let holder = FileInstanceLock(directory: directory)
            #expect(holder.acquire() == .acquired)
        }

        #expect(FileInstanceLock(directory: directory).acquire() == .acquired)
    }

    @Test func openFailureIsASystemErrorAndIsNotRetried() throws {
        let temporary = try TemporaryDirectory()
        let directory = try Self.preparedDirectory(in: temporary)
        let attempts = Mutex(0)
        let lock = FileInstanceLock(directory: directory) { _ in
            attempts.withLock { $0 += 1 }
            return .failure(AppDirectoryFailure(systemErrorCode: EACCES))
        }

        #expect(lock.acquire() == .systemError(code: EACCES))
        #expect(attempts.withLock { $0 } == 1)
        // Другого способа блокировки и пересоздания файла нет: файл не появился.
        #expect(!FileManager.default.fileExists(atPath: directory.lockFileURL.path))
    }

    @Test func missingDirectoryIsASystemErrorAndNothingIsCreated() throws {
        let temporary = try TemporaryDirectory()
        let directory = AppDirectory(url: temporary.url.appendingPathComponent("absent", isDirectory: true))

        #expect(FileInstanceLock(directory: directory).acquire() == .systemError(code: ENOENT))
        #expect(!FileManager.default.fileExists(atPath: directory.url.path))
    }

    @Test func lockingFailureOtherThanBusyIsASystemError() throws {
        let temporary = try TemporaryDirectory()
        let directory = try Self.preparedDirectory(in: temporary)
        // Дескриптор, который система не блокирует: конец безымянного канала.
        let lock = FileInstanceLock(directory: directory) { _ in
            var ends: [Int32] = [0, 0]
            guard pipe(&ends) == 0 else { return .failure(AppDirectoryFailure(systemErrorCode: errno)) }
            close(ends[1])
            return .success(ends[0])
        }

        #expect(lock.acquire() == .systemError(code: ENOTSUP))
    }

    // MARK: - Блокировка приложения: каталог создаётся в той же операции

    @Test func applicationLockCreatesTheDirectoryAndAcquiresTheLock() throws {
        let temporary = try TemporaryDirectory()
        let directory = AppDirectory(url: temporary.url.appendingPathComponent("Library/WireproxyManager", isDirectory: true))
        let lock = FileInstanceLock.forApplication(directory: directory)

        #expect(lock.acquire() == .acquired)
        #expect(try TemporaryDirectory.permissions(of: directory.url) == 0o700)
        #expect(try TemporaryDirectory.permissions(of: directory.lockFileURL) == 0o600)
        #expect(FileInstanceLock.forApplication(directory: directory).acquire() == .busy)
    }

    @Test func applicationLockReportsDirectoryFailureAsASystemError() throws {
        let temporary = try TemporaryDirectory()
        let blocker = temporary.url.appendingPathComponent("blocker")
        try Data().write(to: blocker)
        let directory = AppDirectory(url: blocker.appendingPathComponent("WireproxyManager", isDirectory: true))

        #expect(FileInstanceLock.forApplication(directory: directory).acquire() == .systemError(code: ENOTDIR))
        #expect(try Data(contentsOf: blocker).isEmpty)
    }
}
