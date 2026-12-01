import CryptoKit
import Foundation
import Testing
import WireproxyCore

/// Канонический снимок конфигурации (R-03, data-model.md `ConfigSnapshot`,
/// contracts/config-subset.md, «Каноническая форма»). Ключи и пароли искусственные.
@Suite struct CanonicalSnapshotTests {
    static let mainPath = "/Users/tester/wireproxy/proxy.ini"
    static let linkedPath = "/Users/tester/wireproxy/wg.ini"
    static let environment = [
        "PATH": "/usr/bin:/bin", "WPM_FIXTURE_PRIVATE_KEY": "d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDI=",
        "WPM_FIXTURE_PASSWORD": "wpm-test-env-password",
    ]

    static func snapshot(
        _ main: String, linked: String? = nil, environment: [String: String] = environment
    ) throws(ConfigRefusal) -> ConfigSnapshot {
        let mainFile = try ConfigSubsetParser.parse(Data(main.utf8), path: mainPath)
        var sources = [ConfigSource(ConfigFileContent(path: mainPath, device: 1, inode: 100, data: Data(main.utf8)))]
        var linkedFile: ParsedConfigFile?
        if let linked {
            linkedFile = try ConfigSubsetParser.parse(Data(linked.utf8), path: linkedPath, mode: .linkedFile)
            sources.append(ConfigSource(ConfigFileContent(path: linkedPath, device: 1, inode: 101, data: Data(linked.utf8))))
        }
        return try ConfigSnapshot.build(
            try ConfigSubsetParser.combine(main: mainFile, linked: linkedFile), sources: sources, applicationEnvironment: environment)
    }

    static func text(_ snapshot: ConfigSnapshot) -> String { String(decoding: snapshot.canonicalText, as: UTF8.self) }

    /// Запись с комментариями, окончаниями строк Windows, иным регистром и секциями в ином порядке.
    static let untidy =
        "\u{FEFF}; proxy configuration\r\n"
        + "[SOCKS5]\r\n"
        + "  bindaddress=127.0.0.1:11080  \r\n"
        + "USERNAME = wpm-test socks user\r\n"
        + "password=$WPM_FIXTURE_PASSWORD\r\n"
        + "\r\n"
        + "[peer]\r\n"
        + "publickey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=\r\n"
        + "Endpoint = vpn.example.org:51820\r\n"
        + "# второй узел\r\n"
        + "[Peer]\r\n"
        + "PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDI=\r\n"
        + "[HTTP]\r\n"
        + "BindAddress = 127.0.0.1:18088\r\n"
        + "tunneldomains = ^example\\.org$\r\n"
        + "TunnelDomains = ^example\\.net$\r\n"
        + "[interface]\r\n"
        + "privatekey = $WPM_FIXTURE_PRIVATE_KEY\r\n"
        + "Address = 10.200.0.2/32\r\n"
        + "ListenPort = 51821\r\n"
        + "Jc = 0x4\r\n"
        + "[udpproxytunnel]\r\n"
        + "BindAddress = [::1]:15353\r\n"
        + "Target = 10.200.0.1:53\r\n"
        + "[tcpservertunnel]\r\n"
        + "listenport = 8080\r\n"
        + "target = 127.0.0.1:3000\r\n"
        + "[resolve]\r\n"
        + "resolvestrategy = ipv4\r\n"

    static let canonical = """
        [Interface]
        privatekey = $WIREPROXY_MANAGER_PRIVATE_KEY
        Address = 10.200.0.2/32
        ListenPort = 51821
        Jc = 0x4

        [Peer]
        publickey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=
        Endpoint = vpn.example.org:51820

        [Peer]
        PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDI=

        [Socks5]
        BindAddress = 127.0.0.1:11080
        Username = $WIREPROXY_MANAGER_SOCKS5_USERNAME_1
        Password = $WIREPROXY_MANAGER_SOCKS5_PASSWORD_1

        [http]
        BindAddress = 127.0.0.1:18088
        TunnelDomains = ^example\\.org$
        TunnelDomains = ^example\\.net$

        [UDPProxyTunnel]
        BindAddress = [::1]:15353
        Target = 10.200.0.1:53

        [TCPServerTunnel]
        ListenPort = 8080
        Target = 127.0.0.1:3000

        [Resolve]
        ResolveStrategy = ipv4

        """

    @Test func textMatchesTheCanonicalFormByteForByte() throws {
        let snapshot = try Self.snapshot(Self.untidy)

        #expect(Self.text(snapshot) == Self.canonical)
        // Только ASCII и перевод строки LF.
        #expect(snapshot.canonicalText.allSatisfy { $0 == 0x0A || (0x20...0x7E).contains($0) })
        #expect(snapshot.digest == SHA256.hash(data: snapshot.canonicalText).map { String(format: "%02x", $0) }.joined())
        #expect(snapshot.digest.count == 64)
    }

    @Test func snapshotCarriesListenersProxiesEnvironmentAndSources() throws {
        let snapshot = try Self.snapshot(Self.untidy)

        // `ListenPort` секции `[Interface]` и `[TCPServerTunnel]` в адреса прослушивания не входят.
        #expect(
            snapshot.listeners == [
                .init(kind: .socks5, host: "127.0.0.1", port: 11080), .init(kind: .http, host: "127.0.0.1", port: 18088),
                .init(kind: .udpProxyTunnel, host: "::1", port: 15353),
            ])
        #expect(
            snapshot.listenAddresses == [
                ListenAddress(host: "127.0.0.1", port: 11080, transport: .tcp),
                ListenAddress(host: "127.0.0.1", port: 18088, transport: .tcp),
                ListenAddress(host: "::1", port: 15353, transport: .udp),
            ])
        #expect(
            snapshot.proxies == [
                ProxyEndpoint(
                    kind: .socks5, host: "127.0.0.1", port: 11080,
                    credentials: .present(ProxyCredentials(username: "wpm-test socks user", password: "wpm-test-env-password")),
                    credentialVariables: ProxyCredentialVariables(
                        username: "WIREPROXY_MANAGER_SOCKS5_USERNAME_1", password: "WIREPROXY_MANAGER_SOCKS5_PASSWORD_1")),
                ProxyEndpoint(kind: .http, host: "127.0.0.1", port: 18088, credentials: .none, credentialVariables: nil),
            ])
        #expect(
            snapshot.environment == [
                "WIREPROXY_MANAGER_PRIVATE_KEY": "d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDI=",
                "WIREPROXY_MANAGER_SOCKS5_USERNAME_1": "wpm-test socks user",
                "WIREPROXY_MANAGER_SOCKS5_PASSWORD_1": "wpm-test-env-password",
            ])
        #expect(
            snapshot.sources == [
                ConfigSource(
                    path: Self.mainPath, device: 1, inode: 100,
                    contentDigest: SHA256.hash(data: Data(Self.untidy.utf8)).map { String(format: "%02x", $0) }.joined())
            ])
        // Значений переменных и учётных данных в тексте снимка нет.
        #expect(!Self.text(snapshot).contains("wpm-test"))
        #expect(!Self.text(snapshot).contains("d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDI="))
    }

    @Test func linkedFileIsEmbeddedAndTheWGConfigLineIsGone() throws {
        let wireguard = "[Interface]\nPrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=\nMTU = 1280\n[Peer]\nPublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=\n"
        let snapshot = try Self.snapshot("WGConfig = wg.ini\n[http]\nBindAddress = 127.0.0.1:18088\n", linked: wireguard)

        #expect(
            Self.text(snapshot) == """
                [Interface]
                PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=
                MTU = 1280

                [Peer]
                PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=

                [http]
                BindAddress = 127.0.0.1:18088

                """)
        #expect(!Self.text(snapshot).lowercased().contains("wgconfig"))
        #expect(snapshot.sources.map(\.path) == [Self.mainPath, Self.linkedPath])
        #expect(snapshot.sources.map(\.inode) == [100, 101])
        #expect(snapshot.environment.isEmpty)
    }

    @Test func textHasNoInterpolationAndOnlyServiceReferences() throws {
        let snapshot = try Self.snapshot(Self.untidy)
        let lines = Self.text(snapshot).split(separator: "\n")

        #expect(!Self.text(snapshot).contains("%("))
        let references = lines.compactMap { line -> String? in
            guard let equals = line.range(of: " = "), line[equals.upperBound...].hasPrefix("$") else { return nil }
            return String(line[equals.upperBound...].dropFirst())
        }
        #expect(
            references == [
                "WIREPROXY_MANAGER_PRIVATE_KEY", "WIREPROXY_MANAGER_SOCKS5_USERNAME_1", "WIREPROXY_MANAGER_SOCKS5_PASSWORD_1",
            ])
        #expect(references.allSatisfy { snapshot.environment[$0] != nil })
        // Строка ключа: имя, пробел, `=`, пробел, значение; комментариев нет.
        #expect(lines.allSatisfy { $0.hasPrefix("[") || $0.contains(" = ") })
        #expect(lines.allSatisfy { !$0.hasPrefix("#") && !$0.hasPrefix(";") })
    }

    @Test func parsingTheSnapshotAgainGivesTheSameData() throws {
        let snapshot = try Self.snapshot(Self.untidy)

        // Разборщик приложения читает собственный снимок: служебные ссылки стоят на своих местах.
        let file = try ConfigSubsetParser.parse(snapshot.canonicalText, path: Self.mainPath, mode: .snapshot)
        let again = try ConfigSnapshot.build(
            try ConfigSubsetParser.combine(main: file, linked: nil), sources: snapshot.sources,
            applicationEnvironment: snapshot.environment)

        #expect(again == snapshot)
        #expect(Self.text(again) == Self.canonical)
    }

    @Test func serviceReferenceInAnotherPlaceIsNotAcceptedEvenInASnapshot() {
        func refusal(_ text: String, mode: ConfigSubsetParser.Mode) -> ConfigRefusalKind? {
            do throws(ConfigRefusal) {
                _ = try ConfigSubsetParser.parse(Data(text.utf8), path: Self.mainPath, mode: mode)
                return nil
            } catch {
                return error.kind
            }
        }
        let own = "[http]\nBindAddress = 127.0.0.1:18088\nPassword = $WIREPROXY_MANAGER_HTTP_PASSWORD_1\n"
        let second = "[http]\nBindAddress = 127.0.0.1:18088\n" + "[http]\nBindAddress = 127.0.0.1:18089\nPassword = $WIREPROXY_MANAGER_HTTP_PASSWORD_2\n"

        #expect(refusal(own, mode: .snapshot) == nil)
        #expect(refusal(second, mode: .snapshot) == nil)
        #expect(refusal("[Interface]\nPrivateKey = $WIREPROXY_MANAGER_PRIVATE_KEY\n", mode: .snapshot) == nil)
        // В файле пользователя такая ссылка не принимается никогда.
        #expect(refusal(own, mode: .userFile) == .reservedVariableName)
        // Чужой номер, чужой вид секции, чужой ключ, имя сборки.
        #expect(refusal("[http]\nBindAddress = 127.0.0.1:18088\nPassword = $WIREPROXY_MANAGER_HTTP_PASSWORD_2\n", mode: .snapshot) == .reservedVariableName)
        #expect(refusal("[Socks5]\nBindAddress = 127.0.0.1:11080\nPassword = $WIREPROXY_MANAGER_HTTP_PASSWORD_1\n", mode: .snapshot) == .reservedVariableName)
        #expect(refusal("[http]\nBindAddress = 127.0.0.1:18088\nPassword = $WIREPROXY_MANAGER_HTTP_USERNAME_1\n", mode: .snapshot) == .reservedVariableName)
        #expect(refusal("[http]\nBindAddress = 127.0.0.1:18088\nPassword = $WIREPROXY_MANAGER_TOKEN\n", mode: .snapshot) == .reservedVariableName)
        #expect(refusal("[http]\nBindAddress = 127.0.0.1:18088\nPassword = $WIREPROXY_ADMIN\n", mode: .snapshot) == .reservedVariableName)
        #expect(refusal("[Interface]\nPrivateKey = $WIREPROXY_MANAGER_HTTP_PASSWORD_1\n", mode: .snapshot) == .reservedVariableName)
        // Ключ `WGConfig` в снимке не допускается.
        #expect(refusal("WGConfig = wg.ini\n" + own, mode: .snapshot) == .keyOutsideSection)
    }

    @Test func refusalOfTheEnvironmentStopsTheSnapshot() {
        #expect(throws: ConfigRefusal(.variableNotSet, file: Self.mainPath, section: .interface, key: .privateKey)) {
            _ = try Self.snapshot(Self.untidy, environment: ["WPM_FIXTURE_PASSWORD": "wpm-test-env-password"])
        }
    }

    @Test func fixtureWithTwoProxiesGivesTheFormOfTheContract() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
        let snapshot = try Self.snapshot(try String(contentsOf: fixtures.appendingPathComponent("valid-http-socks5.ini"), encoding: .utf8))

        #expect(
            Self.text(snapshot) == """
                [Interface]
                PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=
                Address = 10.200.0.2/32
                MTU = 1280

                [Peer]
                PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=
                Endpoint = 127.0.0.1:51820
                AllowedIPs = 0.0.0.0/0

                [http]
                BindAddress = 127.0.0.1:18088
                Username = $WIREPROXY_MANAGER_HTTP_USERNAME_1
                Password = $WIREPROXY_MANAGER_HTTP_PASSWORD_1

                [Socks5]
                BindAddress = 127.0.0.1:11080
                Username = $WIREPROXY_MANAGER_SOCKS5_USERNAME_1
                Password = $WIREPROXY_MANAGER_SOCKS5_PASSWORD_1

                """)
        #expect(snapshot.environment.count == 4)
    }
}
