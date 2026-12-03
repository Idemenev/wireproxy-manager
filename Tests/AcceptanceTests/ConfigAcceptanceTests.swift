import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Приёмочные тесты проверок конфигурации перед запуском (TR-006, SC-019)
/// с заглушкой `FakeWireproxy`. Конфигурации искусственные.
@Suite struct ConfigAcceptanceTests {
    typealias Stand = AcceptanceStand

    @Test(arguments: ["0.0.0.0:18088", "192.168.1.10:18088", "[::]:18088", "localhost:18088", ":18088"])
    func wildcardAndNonLoopbackAddressesBlockTheLaunch(address: String) async throws {
        let stand = try Stand(services: "[http]\nBindAddress = 127.0.0.1:18088\n\n[Socks5]\nBindAddress = \(address)\n")
        defer { stand.cleanUp() }

        #expect(await stand.supervisor.start() == .accepted)

        #expect(await stand.status.process == .stopped)
        let text = try #require(await stand.noticeText())
        #expect(text.hasPrefix("Configuration refused: BindAddress is not a loopback address. File: \(stand.configURL.path). Section: [Socks5]. Key: BindAddress."))
        // Ни проверка, ни процесс не запускались; записи экземпляра нет.
        #expect(try stand.fake.journal().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: stand.recordURL.path))
    }

    @Test func transportSocketOfTheTunnelOutsideLoopbackDoesNotBlock() async throws {
        // `ListenPort` секции `[Interface]` — порт транспортного сокета туннеля (US1-49).
        let port = try Stand.freePort()
        let stand = try Stand()
        defer { stand.cleanUp() }
        try Stand.write(
            "[Interface]\nPrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=\nListenPort = 51820\n\n"
                + "[Peer]\nPublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=\nEndpoint = 203.0.113.10:51820\n\n"
                + "[http]\nBindAddress = 127.0.0.1:\(port)\n", to: stand.configURL)

        #expect(await stand.supervisor.start() == .accepted)

        #expect(await stand.status.process == .running)
        #expect(await stand.status.managed?.listeners == [.init(kind: .http, host: "127.0.0.1", port: port)])
        #expect(await stand.supervisor.stop() == .accepted)
        #expect(await stand.status.process == .stopped)
    }

    @Test(arguments: [0o640, 0o604, 0o644])
    func unsafePermissionsOfTheLinkedFileBlockTheLaunch(mode: Int) async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        let linked = stand.temporary.url.appendingPathComponent("wg.ini")
        try Stand.write(Stand.wireguard, to: linked, mode: mode)
        try Stand.write("WGConfig = wg.ini\n\n[http]\nBindAddress = 127.0.0.1:\(stand.port)\n", to: stand.configURL)

        _ = await stand.supervisor.start()

        #expect(await stand.status.process == .stopped)
        #expect(await stand.noticeText() == "Configuration refused: file is accessible by group or others. File: \(linked.path).")
        #expect(try stand.fake.journal().isEmpty)
        // Права файла пользователя не изменены.
        #expect(try TemporaryDirectory.permissions(of: linked) == mode)
    }

    @Test(arguments: [
        ("Username = wpm-test-user\\", "line continuation"),
        ("BindAddress = 127.0.0.1:18089", "duplicate key"),
        ("Password = \"wpm-test-password\"", "quoted value"),
        ("Username = wpm-test # comment", "comment character in value"),
        ("Username = %(BindAddress)s", "interpolation sequence in value"),
    ])
    func ambiguousConfigurationBlocksTheLaunch(line: String, kind: String) async throws {
        let stand = try Stand(services: "[http]\nBindAddress = 127.0.0.1:18088\n\(line)\n")
        defer { stand.cleanUp() }

        _ = await stand.supervisor.start()

        #expect(await stand.status.process == .stopped)
        let text = try #require(await stand.noticeText())
        #expect(text.hasPrefix("Configuration refused: \(kind). File: \(stand.configURL.path)."))
        #expect(try stand.fake.journal().isEmpty)
    }

    @Test func fileChangedBetweenTheCheckAndTheLaunchIsCheckedAgain() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        let otherPort = try Stand.freePort()
        // Файл изменяется, пока идёт предварительная проверка.
        let changed = Stand.wireguard + "[http]\nBindAddress = 127.0.0.1:\(otherPort)\n"
        let control: [String: Any] = ["check": ["writeFilePath": stand.configURL.path, "writeFileContent": changed]]
        try stand.fake.writeControl(String(decoding: try JSONSerialization.data(withJSONObject: control), as: UTF8.self))

        #expect(await stand.supervisor.start() == .accepted)

        // Новое содержимое прошло проверку заново и только потом запущено.
        #expect(await stand.status.process == .running)
        #expect(await stand.status.managed?.listeners.map(\.port) == [otherPort])
        // Запись о запуске заглушка делает чуть позже, чем приложение подтверждает запуск.
        let journal = try stand.fake.waitForJournal(count: 3)
        try #require(journal.map(\.mode) == ["check", "check", "run"])
        #expect(journal[0].inputSHA256 != journal[1].inputSHA256)
        #expect(journal[1].inputSHA256 == journal[2].inputSHA256)
        _ = await stand.supervisor.stop()
    }

    @Test func linkTargetChangedBetweenTheCheckAndTheLaunchIsCheckedAgain() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        let otherPort = try Stand.freePort()
        let first = stand.temporary.url.appendingPathComponent("first.ini")
        let second = stand.temporary.url.appendingPathComponent("second.ini")
        let link = stand.temporary.url.appendingPathComponent("link.ini")
        try Stand.write(Stand.wireguard + "[http]\nBindAddress = 127.0.0.1:\(stand.port)\n", to: first)
        try Stand.write(Stand.wireguard + "[http]\nBindAddress = 127.0.0.1:\(otherPort)\n", to: second)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        stand.settings.set(link.path, for: .configPath)
        let control: [String: Any] = ["check": ["relinkPath": link.path, "relinkTarget": second.path]]
        try stand.fake.writeControl(String(decoding: try JSONSerialization.data(withJSONObject: control), as: UTF8.self))

        _ = await stand.supervisor.start()

        // Запущено содержимое файла, на который ссылка указывает теперь, и оно проверено.
        #expect(await stand.status.process == .running)
        #expect(await stand.status.managed?.listeners.map(\.port) == [otherPort])
        #expect(try stand.fake.waitForJournal(count: 3).map(\.mode) == ["check", "check", "run"])
        _ = await stand.supervisor.stop()
    }

    @Test func linkRetargetedToAnInvalidFileBlocksTheLaunch() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        let first = stand.temporary.url.appendingPathComponent("first.ini")
        let second = stand.temporary.url.appendingPathComponent("second.ini")
        let link = stand.temporary.url.appendingPathComponent("link.ini")
        try Stand.write(Stand.wireguard + "[http]\nBindAddress = 127.0.0.1:\(stand.port)\n", to: first)
        try Stand.write(Stand.wireguard + "[http]\nBindAddress = 0.0.0.0:\(stand.port)\n", to: second)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        stand.settings.set(link.path, for: .configPath)
        let control: [String: Any] = ["check": ["relinkPath": link.path, "relinkTarget": second.path]]
        try stand.fake.writeControl(String(decoding: try JSONSerialization.data(withJSONObject: control), as: UTF8.self))

        _ = await stand.supervisor.start()

        #expect(await stand.status.process == .stopped)
        #expect(await stand.noticeText()?.hasPrefix("Configuration refused: BindAddress is not a loopback address.") == true)
        #expect(try stand.fake.journal().map(\.mode) == ["check"])
        #expect(!FileManager.default.fileExists(atPath: stand.recordURL.path))
    }
}
