import Foundation
import Testing
import WireproxyCore

/// Каталог собственных сообщений приложения (R-26, TR-005, data-model.md `DiagnosticMessage`).
@Suite struct DiagnosticMessageTests {
    /// Искусственный секрет: в сообщениях приложения его быть не должно.
    static let secret = "wpm-test-secret-7f3a"

    static func path(_ text: String) throws -> FilePath {
        try #require(FilePath(text))
    }

    static func endpoint(_ address: String, _ port: UInt16) throws -> SocketEndpoint {
        SocketEndpoint(address: try #require(IPAddress(address)), port: port)
    }

    /// По одному сообщению с полями и без полей на каждый вид из contracts/ui.md.
    static func samples() throws -> [(message: DiagnosticMessage, text: String)] {
        let binary = try path("/Users/tester/awg-wireproxy/build/wireproxy")
        let config = try path("/Users/tester/.config/wireproxy/proxy.ini")
        let lock = try path("/Users/tester/Library/Application Support/WireproxyManager/instance.lock")
        let http = ProxyReference(kind: .http, endpoint: try endpoint("127.0.0.1", 8088))
        let socks = ProxyReference(kind: .socks5, endpoint: try endpoint("::1", 1080))
        let target = CheckTarget(host: try #require(DomainName("www.gstatic.com")), port: 443)
        let posix13 = SystemErrorInfo(category: .posix, code: 13)

        return [
            (.connectivityCheckFailed(reason: .timedOut, details: nil), "Connection timed out"),
            (.connectivityCheckFailed(reason: .connectionFailed, details: nil), "Connection failed"),
            (.connectivityCheckFailed(reason: .unexpectedResponse, details: nil), "Unexpected response"),
            (.connectivityCheckFailed(reason: .tlsError, details: nil), "TLS error"),
            (
                .connectivityCheckFailed(
                    reason: .connectionFailed,
                    details: ConnectivityFailureDetails(
                        proxy: http, target: target, error: SystemErrorInfo(category: .urlLoading, code: -1004))
                ),
                "HTTP proxy 127.0.0.1:8088: Connection failed. Check target: www.gstatic.com:443. Error: URL -1004."
            ),
            (
                .connectivityCheckFailed(
                    reason: .timedOut,
                    details: ConnectivityFailureDetails(proxy: socks, target: target, error: nil)
                ),
                "SOCKS5 proxy [::1]:1080: Connection timed out. Check target: www.gstatic.com:443."
            ),
            (.launchFailed(nil), "Launch failed."),
            (
                .launchFailed(LaunchFailureDetails(executable: binary, error: SystemErrorInfo(category: .posix, code: 2))),
                "Launch failed. File: /Users/tester/awg-wireproxy/build/wireproxy. Error: POSIX 2."
            ),
            (.processCrashed(nil), "Process exited for an unknown reason."),
            (.processCrashed(.exitCode(3)), "Process exited with code 3."),
            (.processCrashed(.signal(9)), "Process terminated by signal 9."),
            (.stopFailed, "Stop failed"),
            (.previousProcessUnverifiable, "Previous wireproxy process cannot be verified."),
            (.singleInstanceCheckFailed(nil), "Wireproxy Manager cannot start: single-instance check failed."),
            (
                .singleInstanceCheckFailed(SingleInstanceFailureDetails(lockFile: lock, error: posix13)),
                "Wireproxy Manager cannot start: single-instance check failed. "
                    + "File: /Users/tester/Library/Application Support/WireproxyManager/instance.lock. Error: POSIX 13."
            ),
            (
                .proxyCredentialsNotRecovered(nil),
                "Proxy credentials could not be recovered. Restart wireproxy to resume connection checks."
            ),
            (
                .proxyCredentialsNotRecovered(http),
                "HTTP proxy 127.0.0.1:8088: Proxy credentials could not be recovered. "
                    + "Restart wireproxy to resume connection checks."
            ),
            (
                .proxyAddressUnavailable([try endpoint("127.0.0.1", 8088), try endpoint("::1", 1080)]),
                "Proxy address unavailable: 127.0.0.1:8088, [::1]:1080"
            ),
            (.configurationRefused(kind: .quotedValue, details: nil), "Configuration refused: quoted value."),
            (
                .configurationRefused(
                    kind: .bindAddressNotAllowed,
                    details: ConfigRefusalDetails(
                        file: config, section: .http, key: .bindAddress, endpoint: try endpoint("192.168.1.10", 8088))
                ),
                "Configuration refused: BindAddress is not a loopback address. "
                    + "File: /Users/tester/.config/wireproxy/proxy.ini. Section: [http]. Key: BindAddress. "
                    + "Address: 192.168.1.10:8088."
            ),
            (
                .configurationRefused(
                    kind: .foreignOwner,
                    details: ConfigRefusalDetails(file: config, section: nil, key: nil, endpoint: nil)
                ),
                "Configuration refused: file is owned by another user. File: /Users/tester/.config/wireproxy/proxy.ini."
            ),
            (.configurationValidated, "Configuration validated"),
            (.configurationRejected(nil), "Configuration rejected by wireproxy."),
            (
                .configurationRejected(PreflightRejectionDetails(configFile: config, cause: .exitCode(1))),
                "Configuration rejected by wireproxy. File: /Users/tester/.config/wireproxy/proxy.ini. Exit code: 1."
            ),
            (
                .configurationRejected(PreflightRejectionDetails(configFile: config, cause: .signal(9))),
                "Configuration rejected by wireproxy. File: /Users/tester/.config/wireproxy/proxy.ini. Signal: 9."
            ),
            (.configurationCheckTimedOut(configFile: nil), "Configuration check timed out."),
            (
                .configurationCheckTimedOut(configFile: config),
                "Configuration check timed out. File: /Users/tester/.config/wireproxy/proxy.ini."
            ),
            (.configurationCheckNotStarted(nil), "Configuration check failed to start."),
            (
                .configurationCheckNotStarted(LaunchFailureDetails(executable: binary, error: posix13)),
                "Configuration check failed to start. File: /Users/tester/awg-wireproxy/build/wireproxy. Error: POSIX 13."
            ),
            (.outputBufferSmallerThanRequested, "Process output buffer is smaller than requested."),
        ]
    }

    @Test func everyKindHasItsCatalogueText() throws {
        let samples = try Self.samples()
        for sample in samples {
            #expect(MessageCatalogue.text(for: sample.message) == sample.text)
        }
        #expect(Set(samples.map(\.message.kind)) == Set(DiagnosticMessage.Kind.allCases))
    }

    @Test func everyConfigRefusalKindHasItsOwnText() {
        let texts = ConfigRefusalKind.allCases.map {
            MessageCatalogue.text(for: .configurationRefused(kind: $0, details: nil))
        }
        #expect(ConfigRefusalKind.allCases.count == 30)
        #expect(Set(texts).count == ConfigRefusalKind.allCases.count)
        for text in texts {
            #expect(text.hasPrefix("Configuration refused: "))
            #expect(text.count > "Configuration refused: .".count)
        }
    }

    /// Обход значения: возвращает поля, тип которых не входит в перечень FR-037.
    static func disallowedFields(in value: Any, at path: String = "message") -> [String] {
        if value is IPAddress || value is DomainName || value is FilePath || value is Int32 || value is UInt16 {
            return []
        }
        let mirror = Mirror(reflecting: value)
        if mirror.children.isEmpty {
            let closed = mirror.displayStyle == .enum || mirror.displayStyle == .optional
                || mirror.displayStyle == .collection
            return closed ? [] : ["\(path): \(type(of: value))"]
        }
        return mirror.children.flatMap { child in
            disallowedFields(in: child.value, at: path + "." + (child.label ?? "_"))
        }
    }

    @Test func fieldsAreOnlyOfAllowedTypes() throws {
        for sample in try Self.samples() {
            #expect(Self.disallowedFields(in: sample.message) == [])
        }
        // Контроль самого обхода: свободную строку и число без типа он находит.
        #expect(Self.disallowedFields(in: (label: "free text", code: Int32(1))) == ["message.label: String"])
        #expect(Self.disallowedFields(in: [3]) == ["message._: Int"])
    }

    @Test func fieldTypesRejectFreeText() {
        #expect(IPAddress("127.0.0.1")?.text == "127.0.0.1")
        #expect(IPAddress("::1")?.text == "::1")
        #expect(IPAddress("fe80::1ff:fe23:4567:890a") != nil)
        #expect(IPAddress("256.1.1.1") == nil)
        #expect(IPAddress("1.2.3") == nil)
        #expect(IPAddress("localhost") == nil)
        #expect(IPAddress("password \(Self.secret)") == nil)
        #expect(IPAddress("") == nil)

        #expect(DomainName("www.gstatic.com")?.text == "www.gstatic.com")
        #expect(DomainName("localhost") != nil)
        #expect(DomainName("bad host") == nil)
        #expect(DomainName("user:\(Self.secret)@example.com") == nil)
        #expect(DomainName("example.com/path") == nil)
        #expect(DomainName("") == nil)
        #expect(DomainName(String(repeating: "a", count: 254)) == nil)

        #expect(FilePath("/etc/wireproxy.ini")?.text == "/etc/wireproxy.ini")
        #expect(FilePath("relative/path") == nil)
        #expect(FilePath(Self.secret) == nil)
        #expect(FilePath("") == nil)
    }

    @Test func systemErrorTextWithSecretDoesNotReachTheMessage() throws {
        let underlying = NSError(
            domain: NSCocoaErrorDomain, code: 260,
            userInfo: [NSLocalizedDescriptionKey: "inner failure \(Self.secret)"])
        let error = NSError(
            domain: NSPOSIXErrorDomain, code: 13,
            userInfo: [
                NSLocalizedDescriptionKey: "open failed: PrivateKey = \(Self.secret)",
                NSLocalizedFailureReasonErrorKey: "reason \(Self.secret)",
                NSUnderlyingErrorKey: underlying,
            ])

        let info = try #require(SystemErrorInfo(error))
        #expect(info == SystemErrorInfo(category: .posix, code: 13))

        let binary = try Self.path("/usr/local/bin/wireproxy")
        let lock = try Self.path("/tmp/wpm/instance.lock")
        let messages: [DiagnosticMessage] = [
            .launchFailed(LaunchFailureDetails(executable: binary, error: info)),
            .configurationCheckNotStarted(LaunchFailureDetails(executable: binary, error: info)),
            .singleInstanceCheckFailed(SingleInstanceFailureDetails(lockFile: lock, error: info)),
        ]
        for message in messages {
            let text = MessageCatalogue.text(for: message)
            #expect(text.contains("Error: POSIX 13."))
            #expect(!text.contains(Self.secret))
            #expect(!text.contains("open failed"))
            #expect(!text.contains("PrivateKey"))
        }
    }

    struct OpaqueFailure: Error {
        var note = "details \(DiagnosticMessageTests.secret)"
    }

    @Test func errorWithoutCodeOrKnownSourceGivesGeneralMessage() {
        // Источник ошибки приложению не известен.
        #expect(SystemErrorInfo(OpaqueFailure()) == nil)
        #expect(SystemErrorInfo(NSError(domain: "com.example.unknown", code: 5)) == nil)
        // Код не помещается в тип поля: кода нет.
        #expect(SystemErrorInfo(NSError(domain: NSPOSIXErrorDomain, code: Int(Int32.max) + 1)) == nil)

        let details = SystemErrorInfo(OpaqueFailure()).flatMap { info in
            FilePath("/usr/local/bin/wireproxy").map { LaunchFailureDetails(executable: $0, error: info) }
        }
        #expect(MessageCatalogue.text(for: .launchFailed(details)) == "Launch failed.")
        #expect(
            MessageCatalogue.text(for: .singleInstanceCheckFailed(nil))
                == "Wireproxy Manager cannot start: single-instance check failed.")
    }

    @Test func checkTargetTakesOnlyHostAndPortOfTheCheckURL() throws {
        let url = try #require(URL(string: "https://user:\(Self.secret)@example.com:8443/probe/\(Self.secret)?token=\(Self.secret)"))
        let target = try #require(CheckTarget(checkURL: url))
        #expect(target.host.text == "example.com")
        #expect(target.port == 8443)

        let defaultURL = try #require(URL(string: "https://www.gstatic.com/generate_204"))
        let defaultPort = try #require(CheckTarget(checkURL: defaultURL))
        #expect(defaultPort.port == 443)

        let proxy = ProxyReference(kind: .http, endpoint: try Self.endpoint("127.0.0.1", 8088))
        let text = MessageCatalogue.text(
            for: .connectivityCheckFailed(
                reason: .tlsError, details: ConnectivityFailureDetails(proxy: proxy, target: target, error: nil)))
        #expect(text == "HTTP proxy 127.0.0.1:8088: TLS error. Check target: example.com:8443.")
        #expect(!text.contains(Self.secret))
        #expect(!text.contains("probe"))
    }
}
