import Foundation
import Testing
import TestSupport
import WireproxyCore

/// Настройки приложения (FR-004, FR-043, FR-044; data-model.md `Settings.binaryPath`,
/// `Settings.configPath`, `Settings.checkURL`).
@Suite struct SettingsTests {
    static let defaultURL = "https://www.gstatic.com/generate_204"

    @Test func emptyStoreGivesNoPathsAndTheDefaultCheckURL() {
        let settings = Settings.load(from: FakeSettingsStore())

        #expect(settings.binaryPath == nil)
        #expect(settings.configPath == nil)
        #expect(settings.checkURL.absoluteString == Self.defaultURL)
        #expect(Settings.defaultCheckURL.absoluteString == Self.defaultURL)
    }

    @Test func savedValuesAreRestored() {
        let store = FakeSettingsStore()
        var settings = Settings.load(from: store)
        settings.binaryPath = "/Users/tester/awg-wireproxy/build/wireproxy"
        settings.configPath = "/Users/tester/.config/wireproxy/proxy.ini"
        let accepted = settings.setCheckURL("https://example.com/check")
        #expect(accepted)
        settings.save(to: store)

        let restored = Settings.load(from: store)
        #expect(restored == settings)
        #expect(restored.binaryPath == "/Users/tester/awg-wireproxy/build/wireproxy")
        #expect(restored.configPath == "/Users/tester/.config/wireproxy/proxy.ini")
        #expect(restored.checkURL.absoluteString == "https://example.com/check")
        #expect(store.snapshot == [
            .binaryPath: "/Users/tester/awg-wireproxy/build/wireproxy",
            .configPath: "/Users/tester/.config/wireproxy/proxy.ini",
            .checkURL: "https://example.com/check",
        ])
    }

    @Test func clearedPathIsRemovedFromTheStore() {
        let store = FakeSettingsStore([.binaryPath: "/usr/local/bin/wireproxy", .configPath: "/etc/wireproxy.ini"])
        var settings = Settings.load(from: store)
        settings.binaryPath = nil
        settings.configPath = ""
        settings.save(to: store)

        #expect(store.snapshot[.binaryPath] == nil)
        #expect(store.snapshot[.configPath] == nil)
        #expect(Settings.load(from: store).configPath == nil)
    }

    @Test(arguments: [
        "http://www.gstatic.com/generate_204",
        "ftp://example.com/file",
        "https://",
        "https:///generate_204",
        "https://exa mple.com/",
        "https://example.com:70000/",
        "www.gstatic.com/generate_204",
        "not a url",
        "",
    ])
    func invalidCheckURLIsRejectedAndThePreviousValueStays(text: String) {
        let store = FakeSettingsStore([.checkURL: "https://example.com/check"])
        var settings = Settings.load(from: store)

        let accepted = settings.setCheckURL(text)
        #expect(!accepted)
        #expect(settings.checkURL.absoluteString == "https://example.com/check")

        settings.save(to: store)
        #expect(store.snapshot[.checkURL] == "https://example.com/check")
    }

    @Test(arguments: [
        "https://www.gstatic.com/generate_204",
        "HTTPS://Example.com",
        "https://example.com:8443/path?x=1",
        "  https://example.com/check\n",
    ])
    func validHTTPSCheckURLIsAccepted(text: String) throws {
        var settings = Settings.load(from: FakeSettingsStore())

        let accepted = settings.setCheckURL(text)
        #expect(accepted)
        #expect(settings.checkURL.scheme?.lowercased() == "https")
        #expect(settings.checkURL.host() != nil)
        #expect(settings.checkURL.absoluteString == text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test func restoreDefaultReturnsTheDefaultCheckURL() {
        let store = FakeSettingsStore([.checkURL: "https://example.com/check"])
        var settings = Settings.load(from: store)
        settings.restoreDefaultCheckURL()
        settings.save(to: store)

        #expect(settings.checkURL.absoluteString == Self.defaultURL)
        #expect(Settings.load(from: store).checkURL.absoluteString == Self.defaultURL)
    }

    @Test func storedCheckURLThatIsNotValidHTTPSFallsBackToTheDefault() {
        let store = FakeSettingsStore([.checkURL: "http://example.com/plain"])

        #expect(Settings.load(from: store).checkURL.absoluteString == Self.defaultURL)
    }
}
