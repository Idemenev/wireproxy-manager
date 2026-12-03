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

    /// Финальное ревью US2 (FR-044): явно указанный порт, не помещающийся в
    /// число, `URLComponents.port` отдаёт как `nil` — как будто порта нет.
    @Test(arguments: [
        "https://example.test:18446744073709551616/status",
        "https://example.test:99999999999999999999999/",
        "https://example.test:65536/",
        "https://example.test:0/",
    ])
    func checkURLWithAPortOutsideTheRangeIsRefused(text: String) {
        var settings = Settings()
        let accepted = settings.setCheckURL(text)
        #expect(!accepted, "\(text)")
        #expect(settings.checkURL == Settings.defaultCheckURL)
        #expect(Settings.validatedCheckURL(text) == nil)
    }

    /// Ведущие нули в явном порте допустимы: значение — то же число.
    @Test(arguments: [("https://example.test:000443/status", UInt16(443)), ("https://example.test:065535/", 65535)])
    func checkURLWithLeadingZerosInThePortIsAccepted(text: String, port: UInt16) throws {
        var settings = Settings()
        let accepted = settings.setCheckURL(text)
        #expect(accepted, "\(text)")
        #expect(CheckParameters.requestPort(of: try #require(URL(string: text))) == port)
    }

    static let unacceptableHosts: [String] = [
        // Пробел, табуляция и перевод строки в узле — в закодированном виде.
        "https://exa%20mple.com/",
        "https://exa%09mple.com/",
        "https://example.com%0d%0a%0d%0aGET%20/evil/",
        "https://example.com%0aX-Injected:1/",
        "https://%00example.com/",
        "https://exa%7fmple.com/",
        // Знаки, которых в имени узла не бывает.
        "https://exa%2fmple.com/",
        "https://exa%40mple.com/",
        "https://exa%25mple.com/",
        // Узел длиннее 253 байт.
        "https://" + String(repeating: "a", count: 254) + "/",
        // Двоеточие — только в числовом адресе IPv6.
        "https://[::1%25lo0]/",
        "https://exa%3ample.com/",
    ]

    @Test(arguments: unacceptableHosts)
    func checkURLWhoseHostCannotBePartOfARequestIsRefused(text: String) {
        // Узел сверяется после раскодирования: таким он подставляется в запросы (FR-044).
        var settings = Settings()
        let accepted = settings.setCheckURL(text)

        #expect(!accepted, "\(text.prefix(40))")
        #expect(settings.checkURL == Settings.defaultCheckURL)
        #expect(Settings.validatedCheckURL(text) == nil)
    }

    static let ordinaryHosts: [String] = [
        "https://www.gstatic.com/generate_204", "https://check.example.com:8443/status?probe=1", "https://1.1.1.1/",
        "https://[::1]:8443/x", "https://[2001:db8::1]/", "https://my_host.internal/ok", "https://EXAMPLE.com./",
        "https://пример.рф/", "https://example.com/a%20b?q=%0d%0a", "https://" + String(repeating: "a", count: 253) + "/",
    ]

    @Test(arguments: ordinaryHosts)
    func checkURLWithAnOrdinaryHostIsAccepted(text: String) {
        // Имя из букв, цифр, `-`, `.`, `_`; адрес IPv4; числовой адрес IPv6. Путь и параметры узла не касаются.
        var settings = Settings()
        let accepted = settings.setCheckURL(text)

        #expect(accepted, "\(text.prefix(40))")
    }

    @Test func storedCheckURLWithAnUnacceptableHostFallsBackToTheDefault() {
        let store = FakeSettingsStore([.checkURL: "https://example.com%0d%0a%0d%0aGET%20/evil/"])

        #expect(Settings.load(from: store).checkURL == Settings.defaultCheckURL)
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

    // MARK: - Адрес проверки и расписание проверок (FR-043, FR-044, FR-069)

    /// Работающий процесс с одним прокси; первая проверка по действующему адресу успешна.
    static func runningScheduler(_ store: FakeSettingsStore) async -> SchedulerHarness {
        let h = SchedulerHarness(checkURL: Settings.load(from: store).checkURL)
        await h.scheduler.processStarted([SchedulerHarness.http])
        #expect(await h.pending(1))
        h.complete(SchedulerHarness.httpPort, .success)
        #expect(await h.reaches([.available(at: h.wall(0))]))
        return h
    }

    @Test func changeOfTheCheckURLWhileTheProcessRunsReplacesTheGenerationAndStartsACheck() async {
        let store = FakeSettingsStore()
        let h = await Self.runningScheduler(store)
        let before = await h.scheduler.schedule.generation

        var settings = Settings.load(from: store)
        let accepted = settings.setCheckURL("https://check.example.com/status")
        #expect(accepted)
        settings.save(to: store)
        await h.scheduler.checkURLChanged(Settings.load(from: store).checkURL)

        // Новая метка поколения, `Checking…`, проверка по новому адресу сразу (US2-7).
        #expect(await h.scheduler.schedule.generation != before)
        #expect(await h.states == [.checking])
        #expect(await h.pending(1))
        #expect(h.probe.requests.map(\.checkURL.absoluteString) == [Self.defaultURL, "https://check.example.com/status"])
        // Адрес сохраняется после перезапуска приложения.
        #expect(Settings.load(from: store).checkURL.absoluteString == "https://check.example.com/status")
    }

    @Test(arguments: ["http://check.example.com/status", "check.example.com", "https://", ""])
    func rejectedCheckURLKeepsThePreviousAddressForTheNextCheck(text: String) async {
        let store = FakeSettingsStore()
        let h = await Self.runningScheduler(store)
        let before = await h.scheduler.schedule.generation

        var settings = Settings.load(from: store)
        let accepted = settings.setCheckURL(text)
        #expect(!accepted)
        settings.save(to: store)
        await h.scheduler.checkURLChanged(Settings.load(from: store).checkURL)

        // Прежний адрес действует: метка прежняя, новой проверки нет (US2-28).
        #expect(await h.scheduler.schedule.generation == before)
        #expect(await h.settles(pending: 0))
        #expect(await h.states == [.available(at: h.wall(0))])
        // Следующая проверка идёт к прежнему адресу.
        h.advance(.seconds(60))
        #expect(await h.pending(1))
        #expect(h.probe.requests.map(\.checkURL.absoluteString) == [Self.defaultURL, Self.defaultURL])
    }

    @Test func restoredDefaultCheckURLIsCheckedAgain() async {
        let store = FakeSettingsStore()
        var settings = Settings.load(from: store)
        let accepted = settings.setCheckURL("https://check.example.com/status")
        #expect(accepted)
        settings.save(to: store)
        let h = await Self.runningScheduler(store)
        #expect(h.probe.requests.map(\.expectedResponse) == [.anySuccess])

        settings.restoreDefaultCheckURL()
        settings.save(to: store)
        await h.scheduler.checkURLChanged(Settings.load(from: store).checkURL)

        // Проверки снова идут к адресу по умолчанию: успешен только код 204 (US2-9, FR-022).
        #expect(await h.pending(1))
        #expect(h.probe.requests.last?.checkURL.absoluteString == Self.defaultURL)
        #expect(h.probe.requests.last?.expectedResponse == .noContent)
    }

    @Test func changeOfTheCheckURLWithoutARunningProcessStartsNoCheck() async {
        let h = SchedulerHarness()
        await h.scheduler.checkURLChanged(URL(string: "https://check.example.com/status")!)
        #expect(await h.settles(pending: 0))
        #expect(h.clock.pendingTimerCount == 0)

        // Запущенный позже процесс проверяется по действующему адресу.
        await h.scheduler.processStarted([SchedulerHarness.http])
        #expect(await h.pending(1))
        #expect(h.probe.requests.map(\.checkURL.absoluteString) == ["https://check.example.com/status"])
    }
}
