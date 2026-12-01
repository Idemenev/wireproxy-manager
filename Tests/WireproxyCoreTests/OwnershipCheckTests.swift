import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Запись экземпляра и проверка принадлежности (R-08, data-model.md `InstanceRecord`,
/// `OwnershipCheck`) с подставным источником сведений о процессах.
@Suite struct OwnershipCheckTests {
    static let marker = "6F1B2C3D-0000-4000-8000-00000000A001"
    static let path = "/Users/tester/awg-wireproxy/build/wireproxy"
    static let user: UInt32 = 501
    static let start = ProcessStartTime(seconds: 1_796_040_001, microseconds: 123_456)

    static func launching() -> InstanceRecord {
        .launching(
            bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: marker, executablePath: path,
            listeners: [.init(kind: .http, host: "127.0.0.1", port: 8088), .init(kind: .socks5, host: "::1", port: 1080)],
            proxies: [
                .init(
                    kind: .http, host: "127.0.0.1", port: 8088,
                    usernameVariable: "WIREPROXY_MANAGER_HTTP_USERNAME_1",
                    passwordVariable: "WIREPROXY_MANAGER_HTTP_PASSWORD_1"),
                .init(kind: .socks5, host: "::1", port: 1080, usernameVariable: nil, passwordVariable: nil),
            ])
    }

    static func running(pid: Int32 = 4242, pidVersion: Int32 = 215_414) -> InstanceRecord {
        launching().running(pid: pid, pidVersion: pidVersion, processStartTime: start)
    }

    static func token(_ pid: Int32 = 4242, version: Int32 = 215_414) -> ProcessToken {
        ProcessToken(pid: pid, pidVersion: version, words: [0, 501, 20, 501, 20, UInt32(pid), 0, UInt32(version)])
    }

    static func traits(
        marker: String? = marker, path: String = path, user: UInt32 = user, start: ProcessStartTime = start
    ) -> ProcessTraits {
        var environment = ["WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-password"]
        environment["WIREPROXY_MANAGER_TOKEN"] = marker
        return ProcessTraits(environment: environment, executablePath: path, userID: user, startTime: start)
    }

    static func verifier(_ inspector: FakeProcessInspector) -> OwnershipVerifier {
        OwnershipVerifier(inspector: inspector, currentUserID: user)
    }

    // MARK: - Запись экземпляра

    @Test func recordStatesCarryTheirFields() {
        let launching = Self.launching()
        #expect(launching.state == .launching)
        #expect(launching.bootSessionUUID == "TEST-BOOT-SESSION")
        #expect(launching.launchMarker == Self.marker)
        #expect(launching.executablePath == Self.path)
        #expect(launching.pid == nil && launching.pidVersion == nil && launching.processStartTime == nil)
        #expect(launching.isValid)

        let running = Self.running()
        #expect(running.state == .running)
        #expect(running.pid == 4242)
        #expect(running.pidVersion == 215_414)
        #expect(running.processStartTime == Self.start)
        #expect(running.listeners == launching.listeners && running.proxies == launching.proxies)
        #expect(running.launchMarker == Self.marker)
        #expect(running.isValid)
    }

    @Test func recordSurvivesEncodingInTheStorageFormat() throws {
        for record in [Self.launching(), Self.running()] {
            #expect(InstanceRecord.decoded(from: record.encoded()) == record)
        }
        let object = try #require(try JSONSerialization.jsonObject(with: Self.running().encoded()) as? [String: Any])
        #expect(object["state"] as? String == "running")
        #expect(object["pid"] as? Int == 4242)
        #expect(object["pidVersion"] as? Int == 215_414)
        #expect(object["processStartTime"] as? String == "2026-11-30T12:00:01.123456Z")
        let proxies = try #require(object["proxies"] as? [[String: Any]])
        #expect(proxies[0]["kind"] as? String == "http")
        #expect(proxies[0]["usernameVariable"] as? String == "WIREPROXY_MANAGER_HTTP_USERNAME_1")
        #expect(proxies[1]["passwordVariable"] is NSNull)
        let launching = try #require(try JSONSerialization.jsonObject(with: Self.launching().encoded()) as? [String: Any])
        #expect(launching["pid"] == nil && launching["pidVersion"] == nil && launching["processStartTime"] == nil)
    }

    @Test func invalidRecordsAreNotAccepted() {
        var foreignVariable = Self.launching()
        foreignVariable.proxies[0].passwordVariable = "GODEBUG"
        var crossedKind = Self.launching()
        crossedKind.proxies[0].usernameVariable = "WIREPROXY_MANAGER_SOCKS5_USERNAME_1"
        var crossedRole = Self.launching()
        crossedRole.proxies[0].usernameVariable = "WIREPROXY_MANAGER_HTTP_PASSWORD_1"
        var runningWithoutPID = Self.running()
        runningWithoutPID.pid = nil
        var launchingWithPID = Self.launching()
        launchingWithPID.pid = 7
        var relativePath = Self.launching()
        relativePath.executablePath = "build/wireproxy"
        var badHost = Self.launching()
        badHost.listeners[0].host = "localhost"
        var zeroPort = Self.launching()
        zeroPort.proxies[1].port = 0
        var emptyMarker = Self.launching()
        emptyMarker.launchMarker = ""

        for record in [
            foreignVariable, crossedKind, crossedRole, runningWithoutPID, launchingWithPID, relativePath, badHost,
            zeroPort, emptyMarker,
        ] {
            #expect(!record.isValid)
            #expect(InstanceRecord.decoded(from: record.encoded()) == nil)
        }
        #expect(InstanceRecord.decoded(from: Data("not json".utf8)) == nil)
        #expect(InstanceRecord.decoded(from: Data("{}".utf8)) == nil)
        #expect(InstanceRecord.decoded(from: Data()) == nil)
    }

    // MARK: - Запись в состоянии running

    @Test func matchingProcessIsOwnAndSignalsUseTheFirstToken() {
        let inspector = FakeProcessInspector()
        inspector.setTokens([.success(Self.token())], forPID: 4242)
        inspector.setTraits([.success(Self.traits())], forPID: 4242)

        let result = Self.verifier(inspector).check(Self.running())

        #expect(result == .own(OwnedProcess(token: Self.token(), traits: Self.traits())))
        // Токен — признаки — повторный токен.
        #expect(inspector.tokenCalls == [4242, 4242])
        #expect(inspector.traitsCalls == [4242])
    }

    @Test func missingProcessIsAbsent() {
        let inspector = FakeProcessInspector()
        #expect(Self.verifier(inspector).check(Self.running()) == .absent)
        #expect(inspector.traitsCalls.isEmpty)
    }

    @Test func recordedPIDWithAnotherPIDVersionIsAbsent() {
        // Под записанным PID — другой экземпляр: повторное использование PID либо exec.
        let inspector = FakeProcessInspector()
        inspector.setTokens([.success(Self.token(version: 215_999))], forPID: 4242)
        inspector.setTraits([.success(Self.traits())], forPID: 4242)

        #expect(Self.verifier(inspector).check(Self.running()) == .absent)
        #expect(inspector.traitsCalls.isEmpty)
    }

    @Test func processOfAnotherUserIsAbsent() {
        let lookup = FakeProcessInspector()
        lookup.setTokens([.failure(.otherUser)], forPID: 4242)
        #expect(Self.verifier(lookup).check(Self.running()) == .absent)

        let byTraits = FakeProcessInspector()
        byTraits.setTokens([.success(Self.token())], forPID: 4242)
        byTraits.setTraits([.success(Self.traits(user: 502))], forPID: 4242)
        #expect(Self.verifier(byTraits).check(Self.running()) == .absent)
    }

    @Test func anotherBootSessionIsAbsentWithoutLookingAtProcesses() {
        let inspector = FakeProcessInspector()
        inspector.setBootSessionUUID("ANOTHER-BOOT-SESSION")
        inspector.setTokens([.success(Self.token())], forPID: 4242)
        inspector.setTraits([.success(Self.traits())], forPID: 4242)

        #expect(Self.verifier(inspector).check(Self.running()) == .absent)
        #expect(inspector.tokenCalls.isEmpty)
    }

    @Test func contradictingTraitsAreAmbiguous() {
        for traits in [
            Self.traits(marker: "6F1B2C3D-0000-4000-8000-00000000FFFF"),
            Self.traits(marker: nil),
            Self.traits(path: "/usr/local/bin/other"),
            Self.traits(start: ProcessStartTime(seconds: 1_796_040_001, microseconds: 123_457)),
        ] {
            let inspector = FakeProcessInspector()
            inspector.setTokens([.success(Self.token())], forPID: 4242)
            inspector.setTraits([.success(traits)], forPID: 4242)
            #expect(Self.verifier(inspector).check(Self.running()) == .ambiguous)
        }
    }

    @Test func unavailableDetailsAreUnavailableAndComeBackLater() {
        let inspector = FakeProcessInspector()
        inspector.setTokens([.failure(.unavailable(systemErrorCode: 5)), .success(Self.token())], forPID: 4242)
        inspector.setTraits([.success(Self.traits())], forPID: 4242)
        let verifier = Self.verifier(inspector)

        #expect(verifier.check(Self.running()) == .unavailable)
        // Сведения вернулись: тот же процесс взят под управление.
        #expect(verifier.check(Self.running()) == .own(OwnedProcess(token: Self.token(), traits: Self.traits())))

        let noTraits = FakeProcessInspector()
        noTraits.setTokens([.success(Self.token())], forPID: 4242)
        noTraits.setTraits([.failure(.unavailable(systemErrorCode: 22))], forPID: 4242)
        #expect(Self.verifier(noTraits).check(Self.running()) == .unavailable)

        let noBootSession = FakeProcessInspector()
        noBootSession.setBootSessionUUID(nil)
        #expect(Self.verifier(noBootSession).check(Self.running()) == .unavailable)
    }

    @Test func tokenChangedBetweenTheStepsIsRetriedOnceThenUnavailable() {
        // Токены шагов 1 и 3 различаются и после повтора.
        let changing = FakeProcessInspector()
        changing.setTokens(
            [
                .success(Self.token()), .success(Self.token(version: 215_415)),
                .success(Self.token()), .success(Self.token(version: 215_415)),
            ], forPID: 4242)
        changing.setTraits([.success(Self.traits())], forPID: 4242)
        #expect(Self.verifier(changing).check(Self.running()) == .unavailable)
        #expect(changing.tokenCalls.count == 4)

        // После повтора токены совпали.
        let settled = FakeProcessInspector()
        settled.setTokens(
            [.success(Self.token()), .success(Self.token(version: 215_415)), .success(Self.token())], forPID: 4242)
        settled.setTraits([.success(Self.traits())], forPID: 4242)
        #expect(Self.verifier(settled).check(Self.running()) == .own(OwnedProcess(token: Self.token(), traits: Self.traits())))
    }

    @Test func processGoneBetweenTheStepsIsAbsent() {
        let inspector = FakeProcessInspector()
        inspector.setTokens([.success(Self.token()), .failure(.noSuchProcess)], forPID: 4242)
        inspector.setTraits([.success(Self.traits())], forPID: 4242)
        #expect(Self.verifier(inspector).check(Self.running()) == .absent)
    }

    // MARK: - Запись в состоянии launching: поиск по маркеру

    @Test func launchingRecordFindsTheProcessByMarkerAmongCandidates() {
        let inspector = FakeProcessInspector()
        inspector.setCandidates(.success([300, 4242, 500]))
        // Посторонний экземпляр той же программы без маркера и уже завершившийся кандидат.
        inspector.setTokens([.success(Self.token(300, version: 9))], forPID: 300)
        inspector.setTraits([.success(Self.traits(marker: nil))], forPID: 300)
        inspector.setTokens([.failure(.noSuchProcess)], forPID: 500)
        inspector.setTokens([.success(Self.token())], forPID: 4242)
        inspector.setTraits([.success(Self.traits())], forPID: 4242)

        let result = Self.verifier(inspector).check(Self.launching())

        #expect(result == .own(OwnedProcess(token: Self.token(), traits: Self.traits())))
        #expect(inspector.candidateCalls == [Self.path])
    }

    @Test func launchingRecordWithoutAMarkedProcessIsAbsent() {
        let inspector = FakeProcessInspector()
        inspector.setCandidates(.success([300]))
        inspector.setTokens([.success(Self.token(300, version: 9))], forPID: 300)
        inspector.setTraits([.success(Self.traits(marker: "6F1B2C3D-0000-4000-8000-00000000FFFF"))], forPID: 300)
        #expect(Self.verifier(inspector).check(Self.launching()) == .absent)

        let empty = FakeProcessInspector()
        #expect(Self.verifier(empty).check(Self.launching()) == .absent)
    }

    @Test func markerOnTwoProcessesIsAmbiguous() {
        let inspector = FakeProcessInspector()
        inspector.setCandidates(.success([4242, 4300]))
        for pid in [Int32(4242), 4300] {
            inspector.setTokens([.success(Self.token(pid))], forPID: pid)
            inspector.setTraits([.success(Self.traits())], forPID: pid)
        }
        #expect(Self.verifier(inspector).check(Self.launching()) == .ambiguous)
    }

    @Test func launchingRecordIsUnavailableWhenCandidatesCannotBeInspected() {
        let noList = FakeProcessInspector()
        noList.setCandidates(.failure(.unavailable(systemErrorCode: 1)))
        #expect(Self.verifier(noList).check(Self.launching()) == .unavailable)

        // Один кандидат не читается: вывод «маркера нет ни у кого» сделать нельзя.
        let unreadable = FakeProcessInspector()
        unreadable.setCandidates(.success([300, 4242]))
        unreadable.setTokens([.success(Self.token(300, version: 9))], forPID: 300)
        unreadable.setTraits([.failure(.unavailable(systemErrorCode: 22))], forPID: 300)
        unreadable.setTokens([.success(Self.token())], forPID: 4242)
        unreadable.setTraits([.success(Self.traits())], forPID: 4242)
        #expect(Self.verifier(unreadable).check(Self.launching()) == .unavailable)
    }

    @Test func launchingCandidateWithMarkerButAnotherProgramIsAmbiguous() {
        let inspector = FakeProcessInspector()
        inspector.setCandidates(.success([4242]))
        inspector.setTokens([.success(Self.token())], forPID: 4242)
        inspector.setTraits([.success(Self.traits(path: "/usr/local/bin/other"))], forPID: 4242)
        #expect(Self.verifier(inspector).check(Self.launching()) == .ambiguous)
    }
}
