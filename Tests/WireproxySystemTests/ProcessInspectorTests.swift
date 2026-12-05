import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Сведения о настоящих процессах заглушки (R-08).
@Suite struct ProcessInspectorTests {
    static let marker = "6F1B2C3D-0000-4000-8000-00000000B002"
    static let environment = [
        "WIREPROXY_MANAGER_TOKEN": marker,
        "WIREPROXY_MANAGER_HTTP_USERNAME_1": "wpm-test-user",
        "WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-password",
    ]
    /// Процесс, которого заведомо нет: PID больше наибольшего допустимого.
    static let missingPID: Int32 = 0x3FFF_FFF0
    /// Срок жизни заглушки с запасом: если сигнал по токену не отправлен, она завершится сама.
    static let lifetime = #"{"run": {"exitAfterMilliseconds": 60000}}"#

    @Test func auditTokenIdentifiesTheProcessInstance() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let process = try fake.launch(environment: Self.environment)
        let launched = try TestProcessSignals.system.token(process.processIdentifier)
        defer { TestProcessSignals.system.terminate(launched) }
        _ = try fake.waitForJournal(count: 1)
        let inspector = SystemProcessInspector()

        let token = try inspector.token(forPID: process.processIdentifier).get()
        #expect(token.pid == process.processIdentifier)
        #expect(token.pidVersion != 0)
        #expect(token.words.count == 8)
        #expect(try inspector.token(forPID: process.processIdentifier).get() == token)

        // Другой экземпляр той же программы — другой токен.
        let other = try fake.launch(environment: Self.environment)
        let otherLaunched = try TestProcessSignals.system.token(other.processIdentifier)
        defer { TestProcessSignals.system.terminate(otherLaunched) }
        let otherToken = try inspector.token(forPID: other.processIdentifier).get()
        #expect(otherToken != token)
        #expect(otherToken.pidVersion != token.pidVersion)
    }

    @Test func traitsCarryEnvironmentPathUserAndStartTime() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let before = Date().timeIntervalSince1970
        let process = try fake.launch(environment: Self.environment)
        let launched = try TestProcessSignals.system.token(process.processIdentifier)
        defer { TestProcessSignals.system.terminate(launched) }
        _ = try fake.waitForJournal(count: 1)
        let inspector = SystemProcessInspector()

        let traits = try inspector.traits(forPID: process.processIdentifier).get()

        #expect(traits.environment == Self.environment)
        #expect(traits.executablePath == fake.canonicalExecutablePath)
        #expect(traits.executablePath.hasPrefix("/private/"))
        #expect(SystemProcessInspector.canonicalPath(of: fake.executableURL.path) == traits.executablePath)
        #expect(SystemProcessInspector.canonicalPath(of: "/nonexistent/wireproxy") == nil)
        #expect(traits.userID == getuid())
        #expect(Double(traits.startTime.seconds) >= before - 2 && Double(traits.startTime.seconds) <= Date().timeIntervalSince1970 + 1)
        #expect((0..<1_000_000).contains(traits.startTime.microseconds))
        #expect(try inspector.traits(forPID: process.processIdentifier).get().startTime == traits.startTime)
    }

    @Test func markerIsReadAfterTheParentBecamePIDOne() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let pid = try fake.launchDetached(environment: Self.environment)
        let launched = try TestProcessSignals.system.token(pid)
        defer { TestProcessSignals.system.terminate(launched) }
        let inspector = SystemProcessInspector()

        var parent = proc_bsdinfo()
        proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &parent, Int32(MemoryLayout<proc_bsdinfo>.size))
        #expect(parent.pbi_ppid == 1)

        let traits = try inspector.traits(forPID: pid).get()
        for (name, value) in Self.environment {
            #expect(traits.environment[name] == value)
        }
        #expect(traits.executablePath == fake.canonicalExecutablePath)
        #expect(try inspector.token(forPID: pid).get().pid == pid)
    }

    @Test func candidatesAreProcessesOfTheUserStartedFromTheSameFile() throws {
        let fake = try FakeWireproxyInstallation()
        let other = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        try other.writeControl(Self.lifetime)
        let first = try fake.launch()
        let firstToken = try TestProcessSignals.system.token(first.processIdentifier)
        defer { TestProcessSignals.system.terminate(firstToken) }
        let second = try fake.launch()
        let secondToken = try TestProcessSignals.system.token(second.processIdentifier)
        defer { TestProcessSignals.system.terminate(secondToken) }
        let foreign = try other.launch()
        let foreignToken = try TestProcessSignals.system.token(foreign.processIdentifier)
        defer { TestProcessSignals.system.terminate(foreignToken) }
        let inspector = SystemProcessInspector()
        let path = fake.canonicalExecutablePath

        let candidates = try inspector.processIDs(executablePath: path).get()

        #expect(Set(candidates) == [first.processIdentifier, second.processIdentifier])
        #expect(try inspector.processIDs(executablePath: "/nonexistent/wireproxy").get() == [])
    }

    // MARK: - Полнота поиска кандидатов: отсутствие процесса и недоступность сведений

    @Test func candidateWhoseDetailsAreUnavailableMakesTheSearchUnavailable() {
        let result = SystemProcessInspector.candidates(
            among: [100, 200, 300], executablePath: "/opt/wireproxy",
            lookup: { $0 == 200 ? .unavailable(systemErrorCode: EIO) : nil },
            path: { $0 == 100 ? "/opt/wireproxy" : "/usr/bin/other" })

        #expect(result == .failure(.unavailable(systemErrorCode: EIO)))
    }

    @Test func candidateWhosePathIsNotReadableMakesTheSearchUnavailable() {
        // Процесс есть, а путь его файла система не дала: он мог быть искомым.
        let result = SystemProcessInspector.candidates(
            among: [100, 200], executablePath: "/opt/wireproxy",
            lookup: { _ in nil }, path: { $0 == 100 ? "/opt/wireproxy" : nil })

        #expect(result == .failure(.unavailable(systemErrorCode: nil)))
    }

    @Test func confirmedAbsenceDoesNotMakeTheSearchUnavailable() {
        // 200 — процесса нет; 300 — чужой; 400 завершился между чтением сведений и пути.
        var lookups: [Int32: Int] = [:]
        let result = SystemProcessInspector.candidates(
            among: [0, 100, 200, 300, 400, 500], executablePath: "/opt/wireproxy",
            lookup: { pid in
                lookups[pid, default: 0] += 1
                switch pid {
                case 200: return .noSuchProcess
                case 300: return .otherUser
                case 400: return lookups[pid] == 1 ? nil : .noSuchProcess
                default: return nil
                }
            },
            path: { pid in pid == 400 ? nil : "/opt/wireproxy" })

        #expect(result == .success([100, 500]))
    }

    /// Подставной список процессов: PID от 1 до `total`; без буфера отвечает `reported`.
    static func list(total: Int, reported: Int32) -> (UnsafeMutableRawPointer?, Int32) -> Int32 {
        { buffer, size in
            guard let buffer else { return reported }
            let count = min(total, Int(size) / MemoryLayout<Int32>.size)
            let pids = buffer.bindMemory(to: Int32.self, capacity: count)
            for index in 0..<count { pids[index] = Int32(index + 1) }
            return Int32(count)
        }
    }

    @Test func listThatFillsTheWholeBufferIsNotTakenForComplete() {
        // Процессов всегда больше, чем места в буфере: полнота списка не подтверждена.
        let result = SystemProcessInspector.allProcessIDs(list: Self.list(total: 1_000_000, reported: 4))

        #expect(result == .failure(.unavailable(systemErrorCode: nil)))
    }

    @Test func listIsReadAgainWithALargerBufferUntilItFits() {
        // Процессов стало больше, чем система обещала: чтение повторяется с большим буфером.
        let result = SystemProcessInspector.allProcessIDs(list: Self.list(total: 100, reported: 4))

        #expect(result == .success(Array(1...100)))
    }

    @Test func missingProcessDiffersFromAProcessOfAnotherUser() {
        let inspector = SystemProcessInspector()

        #expect(inspector.token(forPID: Self.missingPID) == .failure(.noSuchProcess))
        #expect(inspector.traits(forPID: Self.missingPID) == .failure(.noSuchProcess))
        // PID 1 принадлежит другому пользователю.
        #expect(inspector.token(forPID: 1) == .failure(.otherUser))
        #expect(inspector.traits(forPID: 1) == .failure(.otherUser))
    }

    @Test func exitedProcessIsMissing() throws {
        let fake = try FakeWireproxyInstallation()
        try fake.writeControl(Self.lifetime)
        let process = try fake.launch()
        let pid = process.processIdentifier
        let launched = try TestProcessSignals.system.token(pid)
        _ = try fake.waitForJournal(count: 1)
        TestProcessSignals.system.terminate(launched)
        process.waitUntilExit()

        #expect(SystemProcessInspector().token(forPID: pid) == .failure(.noSuchProcess))
        #expect(SystemProcessInspector().traits(forPID: pid) == .failure(.noSuchProcess))
    }

    @Test func bootSessionIsStable() throws {
        let inspector = SystemProcessInspector()
        let session = try #require(inspector.bootSessionUUID())
        #expect(UUID(uuidString: session) != nil)
        #expect(inspector.bootSessionUUID() == session)
    }

    @Test func verifierConfirmsARealProcessAndRejectsItAfterExec() throws {
        // Сквозная проверка с логикой принадлежности: свой процесс; после exec — уже нет.
        let fake = try FakeWireproxyInstallation()
        let inspector = SystemProcessInspector()
        try fake.writeControl(Self.lifetime)
        let process = try fake.launch(environment: Self.environment)
        let launched = try TestProcessSignals.system.token(process.processIdentifier)
        defer { TestProcessSignals.system.terminate(launched) }
        _ = try fake.waitForJournal(count: 1)
        let verifier = OwnershipVerifier(inspector: inspector, currentUserID: getuid())
        let launching = InstanceRecord.launching(
            bootSessionUUID: try #require(inspector.bootSessionUUID()), launchMarker: Self.marker,
            executablePath: fake.canonicalExecutablePath, listeners: [], proxies: [])

        guard case .own(let owned) = verifier.check(launching) else {
            Issue.record("the stub was not recognised as own")
            return
        }
        #expect(owned.token.pid == process.processIdentifier)
        let running = launching.running(
            pid: owned.token.pid, pidVersion: owned.token.pidVersion, processStartTime: owned.traits.startTime)
        #expect(verifier.check(running) == .own(owned))

        var foreignMarker = running
        foreignMarker.launchMarker = "6F1B2C3D-0000-4000-8000-00000000FFFF"
        #expect(verifier.check(foreignMarker) == .ambiguous)
        var otherVersion = running
        otherVersion.pidVersion = owned.token.pidVersion &+ 1
        #expect(verifier.check(otherVersion) == .absent)
    }
}
