import Foundation
import Testing
import WireproxyCore

/// Окружение процесса и прокси (R-06, data-model.md `ConfigSnapshot.environment`,
/// `ProxyEndpoint`). Все имена и пароли в тестах искусственные.
@Suite struct ChildEnvironmentTests {
    static let path = "/Users/tester/wireproxy/proxy.ini"
    static let linkedPath = "/Users/tester/wireproxy/wg.ini"
    static let wireguard = """
        [Interface]
        PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=

        [Peer]
        PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=

        """

    /// Окружение приложения в тестах: в нём есть переменные, которые процесс получить не должен.
    static let application = [
        "PATH": "/usr/bin:/bin", "HOME": "/Users/tester", "DYLD_INSERT_LIBRARIES": "/tmp/wpm-test.dylib",
        "GODEBUG": "wpm-test-godebug-value", "WIREPROXY_ADMIN": "wpm-test-admin", "HTTP_PROXY": "http://127.0.0.1:1",
        "WPM_FIXTURE_USER": "wpm-test-env-user", "WPM_FIXTURE_PASSWORD": "wpm-test-env-password",
        "WPM_FIXTURE_PRIVATE_KEY": "d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDI=", "WPM_FIXTURE_EMPTY": "",
    ]

    static func resolve(
        _ services: String, wireguard: String = wireguard, environment: [String: String] = application
    ) throws(ConfigRefusal) -> ChildEnvironment.Resolved {
        let file = try ConfigSubsetParser.parse(Data((wireguard + services).utf8), path: path)
        return try ChildEnvironment.resolve(try ConfigSubsetParser.combine(main: file, linked: nil), applicationEnvironment: environment)
    }

    static func refusal(_ services: String, wireguard: String = wireguard) -> ConfigRefusal? {
        do throws(ConfigRefusal) {
            _ = try resolve(services, wireguard: wireguard)
            return nil
        } catch {
            return error
        }
    }

    static func entries(_ section: ConfigSectionContent) -> [String] {
        section.entries.map { entry in
            switch entry.value {
            case .literal(let value): "\(entry.name) = \(value)"
            case .environmentReference(let name): "\(entry.name) = $\(name)"
            }
        }
    }

    @Test func serviceVariableNamesAreFixed() {
        #expect(ChildEnvironment.privateKeyVariable == "WIREPROXY_MANAGER_PRIVATE_KEY")
        #expect(ChildEnvironment.credentialVariable(.username, of: .http, ordinal: 1) == "WIREPROXY_MANAGER_HTTP_USERNAME_1")
        #expect(ChildEnvironment.credentialVariable(.password, of: .http, ordinal: 1) == "WIREPROXY_MANAGER_HTTP_PASSWORD_1")
        #expect(ChildEnvironment.credentialVariable(.username, of: .socks5, ordinal: 2) == "WIREPROXY_MANAGER_SOCKS5_USERNAME_2")
        #expect(ChildEnvironment.credentialVariable(.password, of: .socks5, ordinal: 12) == "WIREPROXY_MANAGER_SOCKS5_PASSWORD_12")
    }

    @Test func credentialsGivenByValueGoToTheEnvironmentUnderServiceNames() throws {
        let resolved = try Self.resolve(
            """
            [http]
            BindAddress = 127.0.0.1:18088
            Username = wpm-test-http-user
            Password = wpm-test-http-password

            [Socks5]
            BindAddress = [::1]:11080
            Username = wpm-test-socks-user
            Password = wpm-test-socks-password
            """)

        // Только служебные имена: из окружения приложения процесс не получает ничего.
        #expect(
            resolved.environment == [
                "WIREPROXY_MANAGER_HTTP_USERNAME_1": "wpm-test-http-user",
                "WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-http-password",
                "WIREPROXY_MANAGER_SOCKS5_USERNAME_1": "wpm-test-socks-user",
                "WIREPROXY_MANAGER_SOCKS5_PASSWORD_1": "wpm-test-socks-password",
            ])
        // В конфигурации для снимка имя и пароль — всегда служебной ссылкой.
        #expect(
            Self.entries(resolved.config.services[0]) == [
                "BindAddress = 127.0.0.1:18088", "Username = $WIREPROXY_MANAGER_HTTP_USERNAME_1",
                "Password = $WIREPROXY_MANAGER_HTTP_PASSWORD_1",
            ])
        #expect(
            Self.entries(resolved.config.services[1]) == [
                "BindAddress = [::1]:11080", "Username = $WIREPROXY_MANAGER_SOCKS5_USERNAME_1",
                "Password = $WIREPROXY_MANAGER_SOCKS5_PASSWORD_1",
            ])
        // Приватный ключ, заданный значением, остаётся значением.
        #expect(Self.entries(resolved.config.interface) == ["PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE="])

        #expect(
            resolved.proxies == [
                ProxyEndpoint(
                    kind: .http, host: "127.0.0.1", port: 18088,
                    credentials: .present(ProxyCredentials(username: "wpm-test-http-user", password: "wpm-test-http-password")),
                    credentialVariables: ProxyCredentialVariables(
                        username: "WIREPROXY_MANAGER_HTTP_USERNAME_1", password: "WIREPROXY_MANAGER_HTTP_PASSWORD_1")),
                ProxyEndpoint(
                    kind: .socks5, host: "::1", port: 11080,
                    credentials: .present(ProxyCredentials(username: "wpm-test-socks-user", password: "wpm-test-socks-password")),
                    credentialVariables: ProxyCredentialVariables(
                        username: "WIREPROXY_MANAGER_SOCKS5_USERNAME_1", password: "WIREPROXY_MANAGER_SOCKS5_PASSWORD_1")),
            ])
    }

    @Test func numberIsTheOrdinalOfTheSectionOfItsKind() throws {
        let resolved = try Self.resolve(
            """
            [http]
            BindAddress = 127.0.0.1:18088

            [Socks5]
            BindAddress = 127.0.0.1:11080
            Password = wpm-test-socks-1

            [SNI]
            BindAddress = 127.0.0.1:10443

            [http]
            BindAddress = 127.0.0.1:18089
            Username = wpm-test-http-2

            [Socks5]
            BindAddress = 127.0.0.1:11081
            Username = wpm-test-socks-2
            Password = wpm-test-socks-2-password
            """)

        // HTTP и SOCKS5 нумеруются раздельно; секция без имени и пароля номер занимает.
        // Переменная задаётся, только если у секции есть соответствующий ключ.
        #expect(
            resolved.environment == [
                "WIREPROXY_MANAGER_SOCKS5_PASSWORD_1": "wpm-test-socks-1",
                "WIREPROXY_MANAGER_HTTP_USERNAME_2": "wpm-test-http-2",
                "WIREPROXY_MANAGER_SOCKS5_USERNAME_2": "wpm-test-socks-2",
                "WIREPROXY_MANAGER_SOCKS5_PASSWORD_2": "wpm-test-socks-2-password",
            ])
        #expect(resolved.proxies.map(\.kind) == [.http, .socks5, .http, .socks5])
        #expect(resolved.proxies.map(\.port) == [18088, 11080, 18089, 11081])
        #expect(resolved.proxies[0].credentials == .none)
        #expect(resolved.proxies[0].credentialVariables == nil)
        #expect(resolved.proxies[1].credentials == .present(ProxyCredentials(username: "", password: "wpm-test-socks-1")))
        #expect(resolved.proxies[1].credentialVariables == ProxyCredentialVariables(username: nil, password: "WIREPROXY_MANAGER_SOCKS5_PASSWORD_1"))
        #expect(resolved.proxies[2].credentials == .present(ProxyCredentials(username: "wpm-test-http-2", password: "")))
        #expect(resolved.proxies[2].credentialVariables == ProxyCredentialVariables(username: "WIREPROXY_MANAGER_HTTP_USERNAME_2", password: nil))
    }

    @Test func referencesOfTheUserAreReplacedByServiceNames() throws {
        let resolved = try Self.resolve(
            """
            [http]
            BindAddress = 127.0.0.1:18088
            Username = $WPM_FIXTURE_USER
            Password = $GODEBUG
            """,
            wireguard: "[Interface]\nPrivateKey = $WPM_FIXTURE_PRIVATE_KEY\n\n[Peer]\nPublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=\n\n")

        // Значение приходит под служебным именем; имени, выбранного пользователем, в окружении нет.
        #expect(
            resolved.environment == [
                "WIREPROXY_MANAGER_PRIVATE_KEY": "d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDI=",
                "WIREPROXY_MANAGER_HTTP_USERNAME_1": "wpm-test-env-user",
                "WIREPROXY_MANAGER_HTTP_PASSWORD_1": "wpm-test-godebug-value",
            ])
        #expect(resolved.environment["GODEBUG"] == nil)
        #expect(Self.entries(resolved.config.interface) == ["PrivateKey = $WIREPROXY_MANAGER_PRIVATE_KEY"])
        #expect(
            Self.entries(resolved.config.services[0]) == [
                "BindAddress = 127.0.0.1:18088", "Username = $WIREPROXY_MANAGER_HTTP_USERNAME_1",
                "Password = $WIREPROXY_MANAGER_HTTP_PASSWORD_1",
            ])
        #expect(
            resolved.proxies[0].credentials
                == .present(ProxyCredentials(username: "wpm-test-env-user", password: "wpm-test-godebug-value")))
    }

    @Test func variableThatIsNotSetOrIsEmptyIsRefused() {
        let http = "[http]\nBindAddress = 127.0.0.1:18088\n"
        #expect(
            Self.refusal(http + "Password = $WPM_FIXTURE_UNSET_VARIABLE")
                == ConfigRefusal(.variableNotSet, file: Self.path, section: .http, key: .password))
        #expect(
            Self.refusal(http + "Username = $WPM_FIXTURE_EMPTY")
                == ConfigRefusal(.variableNotSet, file: Self.path, section: .http, key: .username))
        #expect(
            Self.refusal(http, wireguard: "[Interface]\nPrivateKey = $WPM_FIXTURE_UNSET_VARIABLE\n[Peer]\nPublicKey = cHVibGlj\n")
                == ConfigRefusal(.variableNotSet, file: Self.path, section: .interface, key: .privateKey))
        // Имена переменных сравниваются с учётом регистра.
        #expect(Self.refusal(http + "Password = $wpm_fixture_password")?.kind == .variableNotSet)
    }

    @Test func reservedNameAndReferenceOutsideTheThreeKeysAreRefused() {
        let http = "[http]\nBindAddress = 127.0.0.1:18088\n"
        // Переменная с таким именем в окружении приложения есть, но сослаться на неё нельзя.
        #expect(Self.refusal(http + "Password = $WIREPROXY_ADMIN")?.kind == .reservedVariableName)
        #expect(Self.refusal(http + "Password = $wireproxy_admin")?.kind == .reservedVariableName)
        #expect(Self.refusal(http + "Username = $WireProxy_Manager_HTTP_USERNAME_1")?.kind == .reservedVariableName)
        #expect(Self.refusal(http + "TunnelDomains = $WPM_FIXTURE_USER")?.kind == .environmentReferenceNotAllowed)
        #expect(Self.refusal("[http]\nBindAddress = $WPM_FIXTURE_USER")?.kind == .environmentReferenceNotAllowed)

        // То же для конфигурации, собранной не разборщиком.
        let interface = ConfigSectionContent(
            kind: .interface, file: Self.linkedPath,
            entries: [
                ConfigEntry(name: "PrivateKey", key: .privateKey, value: .literal("cHJpdmF0ZQ==")),
                ConfigEntry(name: "Address", key: nil, value: .environmentReference("WPM_FIXTURE_USER")),
            ])
        let proxy = ConfigSectionContent(
            kind: .http, file: Self.path,
            entries: [
                ConfigEntry(name: "BindAddress", key: .bindAddress, value: .literal("127.0.0.1:18088")),
                ConfigEntry(name: "Password", key: .password, value: .environmentReference("WIREPROXY_ADMIN")),
            ], bindAddress: try? BindAddress.parse("127.0.0.1:18088").get())
        func refusal(_ config: ParsedConfig) -> ConfigRefusal? {
            do throws(ConfigRefusal) {
                _ = try ChildEnvironment.resolve(config, applicationEnvironment: Self.application)
                return nil
            } catch {
                return error
            }
        }
        #expect(
            refusal(ParsedConfig(interface: interface, peers: [], services: []))
                == ConfigRefusal(.environmentReferenceNotAllowed, file: Self.linkedPath, section: .interface))
        var plain = interface
        plain.entries.removeLast()
        #expect(
            refusal(ParsedConfig(interface: plain, peers: [], services: [proxy]))
                == ConfigRefusal(.reservedVariableName, file: Self.path, section: .http, key: .password))
    }

    @Test func valueOfAVariableIsTakenOnce() throws {
        // Окружение передано значением: построение читает его один раз и больше к нему не обращается.
        var environment = Self.application
        let services = "[http]\nBindAddress = 127.0.0.1:18088\nUsername = $WPM_FIXTURE_USER\nPassword = $WPM_FIXTURE_USER\n"
        let first = try Self.resolve(services, environment: environment)
        environment["WPM_FIXTURE_USER"] = "wpm-test-changed"
        let second = try Self.resolve(services, environment: environment)

        #expect(first.environment["WIREPROXY_MANAGER_HTTP_USERNAME_1"] == "wpm-test-env-user")
        #expect(first.environment["WIREPROXY_MANAGER_HTTP_PASSWORD_1"] == "wpm-test-env-user")
        #expect(second.environment["WIREPROXY_MANAGER_HTTP_USERNAME_1"] == "wpm-test-changed")
        #expect(first.proxies[0].credentials == .present(ProxyCredentials(username: "wpm-test-env-user", password: "wpm-test-env-user")))
    }

    @Test func serviceVariableNamesAreValidInTheInstanceRecord() throws {
        // Имена переменных из снимка — те, что принимает запись экземпляра (R-08).
        let resolved = try Self.resolve(
            "[http]\nBindAddress = 127.0.0.1:18088\nUsername = wpm-test-a\nPassword = wpm-test-b\n\n[Socks5]\nBindAddress = 127.0.0.1:11080\nPassword = wpm-test-c\n")
        let record = InstanceRecord.launching(
            bootSessionUUID: "TEST-BOOT-SESSION", launchMarker: "6F1B2C3D-0000-4000-8000-00000000E001",
            executablePath: "/Users/tester/awg-wireproxy/build/wireproxy", listeners: [],
            proxies: resolved.proxies.map {
                InstanceRecord.Proxy(
                    kind: $0.kind, host: $0.host, port: $0.port, usernameVariable: $0.credentialVariables?.username,
                    passwordVariable: $0.credentialVariables?.password)
            })
        #expect(record.isValid)
    }
}
