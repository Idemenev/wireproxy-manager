import Foundation
import Synchronization
import Testing
import TestSupport
import WireproxyCore

/// Подготовка конфигурации и сверка файлов перед запуском (R-03, FR-064).
@Suite struct ConfigPreparationTests {
    static let mainPath = "/Users/tester/wireproxy/proxy.ini"
    static let linkedPath = "/Users/tester/wireproxy/wg.ini"
    static let wireguard = """
        [Interface]
        PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=

        [Peer]
        PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=

        """
    static let services = "[http]\nBindAddress = 127.0.0.1:18088\n"
    static let whole = wireguard + services
    static let linking = "WGConfig = wg.ini\n" + services

    static func content(_ text: String, at path: String = mainPath, device: UInt64 = 1, inode: UInt64 = 100) -> Result<ConfigFileContent, ConfigFileFailure> {
        .success(ConfigFileContent(path: path, device: device, inode: inode, data: Data(text.utf8)))
    }

    static func preparation(_ reader: FakeConfigFileReader, environment: [String: String] = [:]) -> ConfigPreparation {
        ConfigPreparation(reader: reader) { environment }
    }

    static func ports(_ outcome: ConfigPreparation.Outcome) -> [UInt16]? {
        if case .ready(let snapshot) = outcome { snapshot.listeners.map(\.port) } else { nil }
    }

    // MARK: - Чтение, разбор и снимок

    @Test func snapshotIsBuiltFromTheMainAndTheLinkedFile() throws {
        let reader = FakeConfigFileReader()
        reader.setFile(Self.linking, at: Self.mainPath)
        reader.setFile(Self.wireguard, at: Self.linkedPath, inode: 101)

        let snapshot = try Self.preparation(reader).snapshot(configPath: Self.mainPath).get()

        #expect(reader.reads == [Self.mainPath, Self.linkedPath])
        #expect(String(decoding: snapshot.canonicalText, as: UTF8.self) == Self.wireguard + "\n" + Self.services)
        #expect(
            snapshot.sources == [
                ConfigSource(ConfigFileContent(path: Self.mainPath, device: 1, inode: 100, data: Data(Self.linking.utf8))),
                ConfigSource(ConfigFileContent(path: Self.linkedPath, device: 1, inode: 101, data: Data(Self.wireguard.utf8))),
            ])
        #expect(snapshot.listeners == [.init(kind: .http, host: "127.0.0.1", port: 18088)])
    }

    @Test func refusalNamesTheFileItBelongsTo() {
        let reader = FakeConfigFileReader()
        let preparation = Self.preparation(reader)

        #expect(preparation.snapshot(configPath: Self.mainPath) == .failure(ConfigRefusal(.fileMissingOrUnreadable, file: Self.mainPath)))
        reader.setResults([.failure(.hasACL)], at: Self.mainPath)
        #expect(preparation.snapshot(configPath: Self.mainPath) == .failure(ConfigRefusal(.hasACL, file: Self.mainPath)))

        reader.setFile(Self.linking, at: Self.mainPath)
        #expect(preparation.snapshot(configPath: Self.mainPath) == .failure(ConfigRefusal(.fileMissingOrUnreadable, file: Self.linkedPath)))
        reader.setResults([.failure(.foreignOwner)], at: Self.linkedPath)
        #expect(preparation.snapshot(configPath: Self.mainPath) == .failure(ConfigRefusal(.foreignOwner, file: Self.linkedPath)))
        reader.setFile(Self.wireguard + Self.services, at: Self.linkedPath)
        #expect(
            preparation.snapshot(configPath: Self.mainPath)
                == .failure(ConfigRefusal(.invalidLinkedFile, file: Self.linkedPath, section: .http)))
        reader.setFile(Self.whole + "Password = \"wpm-test\"\n", at: Self.mainPath)
        #expect(
            preparation.snapshot(configPath: Self.mainPath)
                == .failure(ConfigRefusal(.quotedValue, file: Self.mainPath, section: .http, key: .password)))
    }

    @Test func environmentOfTheApplicationIsTakenOncePerSnapshot() throws {
        let reader = FakeConfigFileReader()
        reader.setFile(Self.whole + "Username = $WPM_FIXTURE_USER\nPassword = $WPM_FIXTURE_USER\n", at: Self.mainPath)
        let calls = Mutex(0)
        let preparation = ConfigPreparation(reader: reader) {
            let call = calls.withLock { value -> Int in
                value += 1
                return value
            }
            return ["WPM_FIXTURE_USER": "wpm-test-value-\(call)"]
        }

        let snapshot = try preparation.snapshot(configPath: Self.mainPath).get()

        #expect(calls.withLock { $0 } == 1)
        #expect(
            snapshot.environment == [
                "WIREPROXY_MANAGER_HTTP_USERNAME_1": "wpm-test-value-1", "WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-value-1",
            ])
    }

    // MARK: - Сверка перед запуском

    @Test func unchangedFilesGiveTheSnapshotAfterOnePass() {
        let reader = FakeConfigFileReader()
        reader.setFile(Self.linking, at: Self.mainPath)
        reader.setFile(Self.wireguard, at: Self.linkedPath, inode: 101)
        var checked: [ConfigSnapshot] = []

        let outcome = Self.preparation(reader).run(configPath: Self.mainPath) { snapshot in
            checked.append(snapshot)
            return true
        }

        #expect(checked.count == 1)
        #expect(outcome == checked.first.map(ConfigPreparation.Outcome.ready))
        // Чтение для снимка, затем повторное открытие обоих файлов для сверки.
        #expect(reader.reads == [Self.mainPath, Self.linkedPath, Self.mainPath, Self.linkedPath])
    }

    @Test func checksThatDoNotAcceptTheSnapshotStopThePreparation() {
        let reader = FakeConfigFileReader()
        reader.setFile(Self.whole, at: Self.mainPath)

        #expect(Self.preparation(reader).run(configPath: Self.mainPath) { _ in false } == .stopped)
        // Сверки не было: запуск остановлен раньше.
        #expect(reader.reads == [Self.mainPath])
    }

    @Test func refusalOfTheSnapshotComesBeforeTheChecks() {
        let reader = FakeConfigFileReader()
        reader.setFile(Self.services, at: Self.mainPath)
        var checks = 0

        let outcome = Self.preparation(reader).run(configPath: Self.mainPath) { _ in
            checks += 1
            return true
        }

        #expect(outcome == .refused(ConfigRefusal(.interfaceSectionCount, file: Self.mainPath)))
        #expect(checks == 0)
    }

    static let changed = wireguard + "[http]\nBindAddress = 127.0.0.1:18089\n"

    /// Что изменилось в файле между проверкой и запуском.
    static let changes: [(name: String, second: Result<ConfigFileContent, ConfigFileFailure>)] = [
        ("content", content(changed)),
        ("replaced by rename", content(whole, inode: 200)),
        ("link target on another device", content(whole, device: 2)),
        ("content and identity", content(changed, device: 3, inode: 300)),
    ]

    @Test(arguments: changes.indices)
    func changedMainFileMakesTheSnapshotBeBuiltAgain(index: Int) {
        let reader = FakeConfigFileReader()
        reader.setResults([Self.content(Self.whole), Self.changes[index].second], at: Self.mainPath)
        var checked: [ConfigSnapshot] = []

        let outcome = Self.preparation(reader).run(configPath: Self.mainPath) { snapshot in
            checked.append(snapshot)
            return true
        }

        // Новый снимок проходит проверки вызывающей стороны заново.
        #expect(checked.count == 2)
        #expect(checked.first?.sources != checked.last?.sources)
        #expect(outcome == checked.last.map(ConfigPreparation.Outcome.ready))
        #expect(reader.reads.count == 4)
    }

    @Test func changedLinkedFileMakesTheSnapshotBeBuiltAgain() {
        let reader = FakeConfigFileReader()
        reader.setFile(Self.linking, at: Self.mainPath)
        let other = Self.wireguard + "[Peer]\nPublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDI=\n"
        reader.setResults(
            [Self.content(Self.wireguard, at: Self.linkedPath, inode: 101), Self.content(other, at: Self.linkedPath, inode: 101)],
            at: Self.linkedPath)
        var checked: [ConfigSnapshot] = []

        let outcome = Self.preparation(reader).run(configPath: Self.mainPath) { snapshot in
            checked.append(snapshot)
            return true
        }

        #expect(checked.count == 2)
        #expect(checked.last.map { String(decoding: $0.canonicalText, as: UTF8.self).components(separatedBy: "[Peer]").count } == 3)
        #expect(outcome == checked.last.map(ConfigPreparation.Outcome.ready))
    }

    @Test(arguments: [ConfigFileFailure.accessibleByGroupOrOthers, .hasACL, .foreignOwner, .notRegularFile, .missingOrUnreadable])
    func fileThatNoLongerPassesTheChecksIsRefusedAfterTheRebuild(failure: ConfigFileFailure) {
        // Права, список доступа или вид файла изменились между проверкой и запуском.
        let reader = FakeConfigFileReader()
        reader.setResults([Self.content(Self.whole), .failure(failure)], at: Self.mainPath)
        var checks = 0

        let outcome = Self.preparation(reader).run(configPath: Self.mainPath) { _ in
            checks += 1
            return true
        }

        #expect(outcome == .refused(ConfigRefusal(failure, file: Self.mainPath)))
        #expect(checks == 1)

        let linked = FakeConfigFileReader()
        linked.setFile(Self.linking, at: Self.mainPath)
        linked.setResults([Self.content(Self.wireguard, at: Self.linkedPath, inode: 101), .failure(failure)], at: Self.linkedPath)
        #expect(
            Self.preparation(linked).run(configPath: Self.mainPath) { _ in true }
                == .refused(ConfigRefusal(failure, file: Self.linkedPath)))
    }

    @Test func threeMismatchesInARowAreRefused() {
        let reader = FakeConfigFileReader()
        let first = Self.content(Self.whole)
        let second = Self.content(Self.changed)
        reader.setResults([first, second, first, second, first, second, first], at: Self.mainPath)
        var checks = 0

        let outcome = Self.preparation(reader).run(configPath: Self.mainPath) { _ in
            checks += 1
            return true
        }

        #expect(ConfigPreparation.attempts == 3)
        #expect(outcome == .refused(ConfigRefusal(.changedAfterCheckRepeatedly, file: Self.mainPath)))
        #expect(checks == 3)
        #expect(reader.reads.count == 6)
    }

    @Test func secondMismatchStillLeadsToAStart() {
        let reader = FakeConfigFileReader()
        let first = Self.content(Self.whole)
        let second = Self.content(Self.changed)
        reader.setResults([first, second, first, second, second], at: Self.mainPath)

        #expect(Self.ports(Self.preparation(reader).run(configPath: Self.mainPath) { _ in true }) == [18089])
        #expect(reader.reads.count == 6)
    }

    // MARK: - Файлы каталога Tests/Fixtures

    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures", isDirectory: true)
    static let fixtureEnvironment = [
        "WPM_FIXTURE_PRIVATE_KEY": "d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDI=", "WPM_FIXTURE_HTTP_USER": "wpm-test-env-user",
        "WPM_FIXTURE_HTTP_PASSWORD": "wpm-test-env-password", "WPM_FIXTURE_BIND_ADDRESS": "0.0.0.0:18088",
        "WIREPROXY_ADMIN_TOKEN": "wpm-test-admin-token",
    ]

    /// Чтение фикстур: каждый файл каталога под своим именем.
    static func fixtureReader() throws -> FakeConfigFileReader {
        let reader = FakeConfigFileReader()
        for (index, name) in try FileManager.default.contentsOfDirectory(atPath: fixtures.path).sorted().enumerated() where name.hasSuffix(".ini") {
            let text = try String(contentsOf: fixtures.appendingPathComponent(name), encoding: .utf8)
            reader.setFile(text, at: "/fixtures/" + name, inode: UInt64(1000 + index))
        }
        return reader
    }

    @Test func everyRefusedFixtureGivesItsKind() throws {
        let preparation = Self.preparation(try Self.fixtureReader(), environment: Self.fixtureEnvironment)
        let expected: [String: ConfigRefusalKind] = [
            "refused-quoted-value.ini": .quotedValue, "refused-comment-in-value.ini": .commentInValue,
            "refused-line-continuation.ini": .lineContinuation, "refused-malformed-line.ini": .malformedLine,
            "refused-empty-value.ini": .emptyValue, "refused-malformed-section-header.ini": .malformedSectionHeader,
            "refused-duplicate-key.ini": .duplicateKey, "refused-invalid-character.ini": .invalidCharacter,
            "refused-key-outside-section.ini": .keyOutsideSection, "refused-interpolation.ini": .interpolationInValue,
            "refused-unsupported-section.ini": .unsupportedSection, "refused-unsupported-key.ini": .unsupportedKey,
            "refused-required-key-missing.ini": .requiredKeyMissing,
            "refused-no-interface.ini": .interfaceSectionCount, "refused-two-interfaces.ini": .interfaceSectionCount,
            "refused-no-peer.ini": .missingPeer, "refused-no-proxy.ini": .missingProxy,
            "refused-linked-file-invalid.ini": .invalidLinkedFile, "refused-bind-address-missing.ini": .bindAddressMissing,
            "refused-bind-address-not-loopback.ini": .bindAddressNotAllowed,
            "refused-bind-address-malformed.ini": .bindAddressMalformed,
            "refused-env-reference-not-allowed.ini": .environmentReferenceNotAllowed,
            "refused-reserved-variable-name.ini": .reservedVariableName, "refused-variable-not-set.ini": .variableNotSet,
        ]
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.fixtures.path).filter { $0.hasPrefix("refused-") }.sorted()

        // Каждому файлу с отказом соответствует свой вид.
        #expect(names == expected.keys.sorted())
        for name in names {
            let kind: ConfigRefusalKind? =
                if case .failure(let refusal) = preparation.snapshot(configPath: "/fixtures/" + name) { refusal.kind } else { nil }
            #expect(kind == expected[name], "\(name)")
        }
    }

    @Test(arguments: [
        "valid-single-proxy.ini", "valid-http-socks5.ini", "valid-linked.ini", "valid-env-references.ini", "valid-all-services.ini",
    ])
    func everyValidFixtureGivesASnapshot(name: String) throws {
        let reader = try Self.fixtureReader()
        let outcome = Self.preparation(reader, environment: Self.fixtureEnvironment).run(configPath: "/fixtures/" + name) { _ in true }

        guard case .ready(let snapshot) = outcome else {
            Issue.record("\(name): \(outcome)")
            return
        }
        #expect(snapshot.proxies.first?.port == 18088)
        #expect(!String(decoding: snapshot.canonicalText, as: UTF8.self).contains("WPM_FIXTURE"))
        if name == "valid-env-references.ini" {
            #expect(
                snapshot.environment == [
                    "WIREPROXY_MANAGER_PRIVATE_KEY": "d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDI=",
                    "WIREPROXY_MANAGER_HTTP_USERNAME_1": "wpm-test-env-user", "WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-env-password",
                ])
        }
        if name == "valid-all-services.ini" {
            #expect(
                snapshot.listenAddresses == [
                    ListenAddress(host: "127.0.0.1", port: 18088, transport: .tcp), ListenAddress(host: "::1", port: 11080, transport: .tcp),
                    ListenAddress(host: "127.0.0.1", port: 10443, transport: .tcp),
                    ListenAddress(host: "127.0.0.1", port: 12222, transport: .tcp),
                    ListenAddress(host: "127.0.0.1", port: 15353, transport: .udp),
                ])
        }
        if name == "valid-linked.ini" {
            #expect(snapshot.sources.map(\.path) == ["/fixtures/valid-linked.ini", "/fixtures/valid-linked-wg.ini"])
        }
    }
}
