import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Искусственные секреты при запуске (US1-50, TR-005): их нет в аргументах
/// процессов, в записи экземпляра и в сообщениях приложения.
@Suite struct LaunchSecretsAcceptanceTests {
    typealias Stand = AcceptanceStand

    static let user = "wpm-test-secret-user-51ab"
    static let password = "wpm-test-secret-password-77c2"
    static let privateKey = "d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE="
    static let secrets = [user, password, privateKey]

    static func services(_ port: UInt16, password: String = password) -> String {
        "[http]\nBindAddress = 127.0.0.1:\(port)\nUsername = \(user)\nPassword = \(password)\n"
    }

    @Test func secretsAreNotInArgumentsNorInTheInstanceRecord() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        try Stand.write(Stand.wireguard + Self.services(stand.port), to: stand.configURL)

        #expect(await stand.supervisor.start() == .accepted)
        #expect(await stand.status.process == .running)

        let journal = try stand.fake.waitForJournal(count: 2)
        try #require(journal.map(\.arguments) == [["-n", "-c", "/dev/stdin"], ["-c", "/dev/stdin"]])
        for entry in journal {
            #expect(entry.arguments.allSatisfy { argument in Self.secrets.allSatisfy { !argument.contains($0) } })
        }
        // Учётные данные доходят до процессов только под служебными именами окружения.
        #expect(journal[0].environment == ["WIREPROXY_MANAGER_HTTP_USERNAME_1": Self.user, "WIREPROXY_MANAGER_HTTP_PASSWORD_1": Self.password])
        #expect(Set(journal[1].environment.keys) == ["WIREPROXY_MANAGER_HTTP_USERNAME_1", "WIREPROXY_MANAGER_HTTP_PASSWORD_1", "WIREPROXY_MANAGER_TOKEN"])

        // В записи экземпляра — только имена переменных.
        let record = try String(contentsOf: stand.recordURL, encoding: .utf8)
        #expect(Self.secrets.allSatisfy { !record.contains($0) })
        #expect(record.contains("WIREPROXY_MANAGER_HTTP_PASSWORD_1"))
        // И в записях приложения секретов нет.
        #expect(stand.logTexts == ["Configuration validated"])

        _ = await stand.supervisor.stop()
        #expect(await stand.status.process == .stopped)
    }

    @Test func refusalOfTheConfigurationDoesNotQuoteIt() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        try Stand.write(Stand.wireguard + Self.services(stand.port, password: "\"\(Self.password)\""), to: stand.configURL)

        _ = await stand.supervisor.start()

        let text = try #require(await stand.noticeText())
        #expect(text == "Configuration refused: quoted value. File: \(stand.configURL.path). Section: [http]. Key: Password.")
        #expect(Self.secrets.allSatisfy { !text.contains($0) })
        #expect(stand.logTexts.allSatisfy { line in Self.secrets.allSatisfy { !line.contains($0) } })
    }

    @Test func rejectionByThePreflightDoesNotQuoteItsOutput() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        try Stand.write(Stand.wireguard + Self.services(stand.port), to: stand.configURL)
        // Процесс проверки печатает секрет и завершается с ошибкой.
        let control: [String: Any] = ["check": ["output": "invalid password \(Self.password) for \(Self.user)\n", "exitCode": 1]]
        try stand.fake.writeControl(String(decoding: try JSONSerialization.data(withJSONObject: control), as: UTF8.self))

        _ = await stand.supervisor.start()

        #expect(await stand.status.process == .stopped)
        let text = try #require(await stand.noticeText())
        #expect(text == "Configuration rejected by wireproxy. File: \(stand.configURL.path). Exit code: 1.")
        #expect(Self.secrets.allSatisfy { !text.contains($0) })
        // В лог — то же сообщение каталога; вывод процесса проверки не сохранён (ревью US3, замечание 3).
        #expect(stand.logTexts == [text])
        #expect(!FileManager.default.fileExists(atPath: stand.recordURL.path))
        #expect(try stand.fake.journal().map(\.mode) == ["check"])
    }

    @Test func launchErrorDoesNotQuoteTheConfiguration() async throws {
        let stand = try Stand()
        defer { stand.cleanUp() }
        try Stand.write(Stand.wireguard + Self.services(stand.port), to: stand.configURL)
        // Исполняемого файла нет: процесс проверки не удалось запустить.
        stand.settings.set(stand.temporary.url.appendingPathComponent("missing-wireproxy").path, for: .binaryPath)

        _ = await stand.supervisor.start()

        let text = try #require(await stand.noticeText())
        #expect(text.hasPrefix("Configuration check failed to start."))
        #expect(Self.secrets.allSatisfy { !text.contains($0) })
    }
}
