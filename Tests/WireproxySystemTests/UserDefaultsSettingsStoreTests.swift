import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem

/// Адаптер настроек на отдельном домене настроек (R-20, contracts/storage.md).
@Suite struct UserDefaultsSettingsStoreTests {
    /// Отдельный домен на каждый тест. Имя домена — полный путь во временном
    /// каталоге теста: файл настроек создаётся там, а не в `~/Library/Preferences`,
    /// и исчезает вместе с каталогом.
    static func withTemporaryDomain(_ body: (String) throws -> Void) throws {
        let temporary = try TemporaryDirectory(prefix: "wpm-settings")
        let domain = temporary.url.appendingPathComponent("settings").path
        defer {
            UserDefaults.standard.removePersistentDomain(forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        try body(domain)
    }

    @Test func writtenValuesAreReadAfterRecreatingTheStore() throws {
        try Self.withTemporaryDomain { domain in
            let store = try #require(UserDefaultsSettingsStore(suiteName: domain))
            store.set("/Users/tester/awg-wireproxy/build/wireproxy", for: .binaryPath)
            store.set("/Users/tester/.config/wireproxy/proxy.ini", for: .configPath)
            store.set("https://example.com/check", for: .checkURL)

            let reopened = try #require(UserDefaultsSettingsStore(suiteName: domain))
            #expect(reopened.string(for: .binaryPath) == "/Users/tester/awg-wireproxy/build/wireproxy")
            #expect(reopened.string(for: .configPath) == "/Users/tester/.config/wireproxy/proxy.ini")
            #expect(reopened.string(for: .checkURL) == "https://example.com/check")

            // В домене только три ключа из contracts/storage.md.
            let stored = UserDefaults.standard.persistentDomain(forName: domain) ?? [:]
            #expect(Set(stored.keys) == ["binaryPath", "configPath", "checkURL"])
        }
    }

    @Test func missingValuesAreNil() throws {
        try Self.withTemporaryDomain { domain in
            let store = try #require(UserDefaultsSettingsStore(suiteName: domain))
            store.set("/usr/local/bin/wireproxy", for: .binaryPath)

            #expect(store.string(for: .binaryPath) == "/usr/local/bin/wireproxy")
            #expect(store.string(for: .configPath) == nil)
            #expect(store.string(for: .checkURL) == nil)
        }
    }

    @Test func settingNilRemovesTheValue() throws {
        try Self.withTemporaryDomain { domain in
            let store = try #require(UserDefaultsSettingsStore(suiteName: domain))
            store.set("/usr/local/bin/wireproxy", for: .binaryPath)
            store.set("/etc/wireproxy.ini", for: .configPath)
            store.set(nil, for: .binaryPath)

            let reopened = try #require(UserDefaultsSettingsStore(suiteName: domain))
            #expect(reopened.string(for: .binaryPath) == nil)
            #expect(reopened.string(for: .configPath) == "/etc/wireproxy.ini")
            #expect(Set((UserDefaults.standard.persistentDomain(forName: domain) ?? [:]).keys) == ["configPath"])
        }
    }
}
