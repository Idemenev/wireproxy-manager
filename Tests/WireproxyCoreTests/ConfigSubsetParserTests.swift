import Foundation
import Testing
import WireproxyCore

/// Разбор строгого подмножества конфигураций (R-04, contracts/config-subset.md).
/// Все ключи, имена и пароли в тестах искусственные.
@Suite struct ConfigSubsetParserTests {
    static let mainPath = "/Users/tester/wireproxy/proxy.ini"
    static let linkedPath = "/Users/tester/wireproxy/wg.ini"

    static let interface = """
        [Interface]
        PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=
        Address = 10.200.0.2/32
        """
    static let peer = """
        [Peer]
        PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=
        Endpoint = 127.0.0.1:51820
        """
    static let http = """
        [http]
        BindAddress = 127.0.0.1:18088
        """

    static func text(_ parts: String...) -> String { parts.joined(separator: "\n\n") + "\n" }

    static func parse(_ text: String, linked: String? = nil) throws(ConfigRefusal) -> ParsedConfig {
        let main = try ConfigSubsetParser.parse(Data(text.utf8), path: mainPath)
        let linkedFile: ParsedConfigFile?
        if let linked {
            linkedFile = try ConfigSubsetParser.parse(Data(linked.utf8), path: linkedPath, mode: .linkedFile)
        } else {
            linkedFile = nil
        }
        return try ConfigSubsetParser.combine(main: main, linked: linkedFile)
    }

    /// Отказ разбора либо `nil`, если конфигурация принята.
    static func refusal(_ text: String, linked: String? = nil) -> ConfigRefusal? {
        do throws(ConfigRefusal) {
            _ = try parse(text, linked: linked)
            return nil
        } catch {
            return error
        }
    }

    /// Конфигурация с одной секцией `[http]`, в которую добавлены строки.
    static func withHTTP(_ lines: String) -> String { text(interface, peer, http + "\n" + lines) }

    // MARK: - Допустимые формы

    @Test func acceptedFormsOfLinesSectionsAndKeys() throws {
        let source =
            "\u{FEFF}# комментарий с символами вне ASCII ; и #\r\n"
            + "; второй вид комментария\r\n"
            + "\r\n"
            + "  [interface]  \r\n"
            + "\tPrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=\t\r\n"
            + "Address=10.200.0.2/32\r\n"
            + "Jc = 4\r\n"
            + "H1 = 0x1f\r\n"
            + "listenport = 51821\r\n"
            + "[PEER]\n"
            + "publickey   =   d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=\n"
            + "AllowedIPs = 0.0.0.0/0, ::/0\n"
            + "[Peer]\n"
            + "PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDI=\n"
            + "[HTTP]\n"
            + "bindaddress = 127.0.0.1:18088\n"
            + "USERNAME = wpm-test user\n"
            + "Password = wpm-test=password\n"
            + "TunnelDomains = ^example\\.org$\n"
            + "tunneldomains = ^example\\.net$\n"
            + "LogDomains = true\n"
            + "[socks5]\n"
            + "BindAddress = [::1]:11080\n"
            + "[sni]\n"
            + "BindAddress = 127.0.0.1:10443\n"
            + "[TCPClientTunnel]\n"
            + "BindAddress = 127.0.0.1:12222\n"
            + "Target = 10.200.0.1:22\n"
            + "[UDPProxyTunnel]\n"
            + "BindAddress = 127.0.0.1:15353\n"
            + "Target = 10.200.0.1:53\n"
            + "InactivityTimeout = 30\n"
            + "[TCPServerTunnel]\n"
            + "ListenPort = 8080\n"
            + "Target = 127.0.0.1:3000\n"
            + "[Resolve]\n"
            + "ResolveStrategy = ipv4"

        let config = try Self.parse(source)

        #expect(config.interface.kind == .interface)
        #expect(config.interface.file == Self.mainPath)
        // Ключи `[Interface]` и `[Peer]` — как в файле; значения без изменений.
        #expect(config.interface.entries.map(\.name) == ["PrivateKey", "Address", "Jc", "H1", "listenport"])
        #expect(config.interface.entries[0].key == .privateKey)
        #expect(config.interface.entries[0].value == .literal("d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE="))
        #expect(config.interface.entries[3].value == .literal("0x1f"))
        #expect(config.interface.entries[4].key == nil)
        #expect(config.interface.bindAddress == nil)
        #expect(config.peers.count == 2)
        #expect(config.peers[0].entries.map(\.name) == ["publickey", "AllowedIPs"])
        #expect(config.peers[0].entries[0].key == .publicKey)
        #expect(config.peers[0].entries[1].value == .literal("0.0.0.0/0, ::/0"))

        #expect(config.services.map(\.kind) == [.http, .socks5, .sni, .tcpClientTunnel, .udpProxyTunnel, .tcpServerTunnel, .resolve])
        let http = config.services[0]
        // Ключи сервисов — в принятом написании; `TunnelDomains` может повторяться.
        #expect(http.entries.map(\.name) == ["BindAddress", "Username", "Password", "TunnelDomains", "TunnelDomains", "LogDomains"])
        #expect(http.entries.map(\.key) == [.bindAddress, .username, .password, .tunnelDomains, .tunnelDomains, .logDomains])
        #expect(http.entries[1].value == .literal("wpm-test user"))
        #expect(http.entries[2].value == .literal("wpm-test=password"))
        #expect(http.bindAddress?.normalized == "127.0.0.1:18088")
        #expect(config.services[1].bindAddress?.normalized == "[::1]:11080")
        #expect(config.services[4].entries.map(\.name) == ["BindAddress", "Target", "InactivityTimeout"])
        #expect(config.services[5].bindAddress == nil)
        #expect(config.services[5].entries.map(\.key) == [.listenPort, .target])
        #expect(config.services[6].entries.map(\.name) == ["ResolveStrategy"])
    }

    @Test func environmentReferencesAreAcceptedInThreeKeys() throws {
        let config = try Self.parse(
            Self.text(
                "[Interface]\nPrivateKey = $WPM_FIXTURE_PRIVATE_KEY", Self.peer,
                Self.http + "\nUsername = $_user1\nPassword = $GODEBUG",
                "[Socks5]\nBindAddress = 127.0.0.1:11080\nPassword = $wpm_fixture_password"))

        #expect(config.interface.entries[0].value == .environmentReference("WPM_FIXTURE_PRIVATE_KEY"))
        #expect(config.services[0].entries[1].value == .environmentReference("_user1"))
        #expect(config.services[0].entries[2].value == .environmentReference("GODEBUG"))
        #expect(config.services[1].entries[1].value == .environmentReference("wpm_fixture_password"))
    }

    // MARK: - Что отклоняется: строки

    struct LineCase: Sendable, CustomTestStringConvertible {
        var lines: String
        var kind: ConfigRefusalKind
        var key: ConfigKey?
        var testDescription: String { "\(kind): \(lines.debugDescription)" }

        init(_ lines: String, _ kind: ConfigRefusalKind, key: ConfigKey? = nil) {
            self.lines = lines
            self.kind = kind
            self.key = key
        }
    }

    @Test(arguments: [
        // Значение в кавычках.
        LineCase("Password = \"wpm-test-password\"", .quotedValue, key: .password),
        LineCase("Password = 'wpm-test-password'", .quotedValue, key: .password),
        LineCase("Username = `wpm-test-user`", .quotedValue, key: .username),
        // Комментарий в значении.
        LineCase("Password = wpm-test;password", .commentInValue, key: .password),
        LineCase("Username = wpm-test#user", .commentInValue, key: .username),
        LineCase("LogDomains = true # comment", .commentInValue, key: .logDomains),
        LineCase("LogDomains = true ; comment", .commentInValue, key: .logDomains),
        // Продолжение строки.
        LineCase("Username = wpm-test-user\\", .lineContinuation),
        LineCase("Username = wpm-test-user \\  ", .lineContinuation),
        // Неверная строка.
        LineCase("LogDomains true", .malformedLine),
        LineCase("LogDomains: true", .malformedLine),
        LineCase("Log:Domains = true", .malformedLine),
        LineCase("Log Domains = true", .malformedLine),
        LineCase("1LogDomains = true", .malformedLine),
        LineCase("Log-Domains = true", .malformedLine),
        LineCase("= true", .malformedLine),
        // Пустое значение.
        LineCase("Username =", .emptyValue, key: .username),
        LineCase("Username =    ", .emptyValue, key: .username),
        // Повтор ключа.
        LineCase("BindAddress = 127.0.0.1:18089", .duplicateKey, key: .bindAddress),
        LineCase("Username = wpm-test-a\nUSERNAME = wpm-test-b", .duplicateKey, key: .username),
        LineCase("LogDomains = true\nLogDomains = true", .duplicateKey, key: .logDomains),
        // Недопустимый символ.
        LineCase("Username = пользователь", .invalidCharacter),
        LineCase("Username = wpm\ttest", .invalidCharacter),
        LineCase("Username = wpm\u{0}test", .invalidCharacter),
        LineCase("Username = wpm\u{7F}test", .invalidCharacter),
        LineCase("Имя = wpm-test", .invalidCharacter),
        LineCase("Username = wpm-test\rPassword = wpm-test", .invalidCharacter),
        // Неподдерживаемый ключ.
        LineCase("CertFile = /nonexistent/wpm-test-cert.pem", .unsupportedKey, key: .certFile),
        LineCase("keyfile = /nonexistent/wpm-test-key.pem", .unsupportedKey, key: .keyFile),
        LineCase("Target = 10.200.0.1:22", .unsupportedKey, key: .target),
        LineCase("Unknown = value", .unsupportedKey),
        // Подстановка в значении.
        LineCase("TunnelDomains = %(Username)s", .interpolationInValue, key: .tunnelDomains),
        LineCase("Password = wpm%(test", .interpolationInValue, key: .password),
        LineCase("Username = %(BindAddress)s", .interpolationInValue, key: .username),
        // Ссылка на окружение не разрешена.
        LineCase("TunnelDomains = $WPM_FIXTURE_DOMAINS", .environmentReferenceNotAllowed, key: .tunnelDomains),
        LineCase("LogDomains = $WPM_FIXTURE_FLAG", .environmentReferenceNotAllowed, key: .logDomains),
        LineCase("Password = $$wpm-test", .environmentReferenceNotAllowed, key: .password),
        LineCase("Password = $", .environmentReferenceNotAllowed, key: .password),
        LineCase("Password = $1WPM", .environmentReferenceNotAllowed, key: .password),
        LineCase("Password = $WPM-FIXTURE", .environmentReferenceNotAllowed, key: .password),
        LineCase("Password = $WPM FIXTURE", .environmentReferenceNotAllowed, key: .password),
        // Зарезервированное имя переменной.
        LineCase("Password = $WIREPROXY_ADMIN", .reservedVariableName, key: .password),
        LineCase("Password = $wireproxy_admin_token", .reservedVariableName, key: .password),
        LineCase("Username = $WireProxy_Manager_Token", .reservedVariableName, key: .username),
        LineCase("Password = $WIREPROXY_MANAGER_HTTP_PASSWORD_1", .reservedVariableName, key: .password),
        LineCase("Password = $WIREPROXY_", .reservedVariableName, key: .password),
    ])
    func lineInAServiceSectionIsRefusedWithItsOwnKind(testCase: LineCase) {
        let refusal = Self.refusal(Self.withHTTP(testCase.lines))

        #expect(refusal?.kind == testCase.kind)
        #expect(refusal?.file == Self.mainPath)
        #expect(refusal?.section == .http)
        #expect(refusal?.key == testCase.key)
        #expect(refusal?.endpoint == nil)
    }

    @Test func rulesOfValuesApplyToEveryKeyOfInterfaceAndPeer() {
        func refusal(interface: String = "", peer: String = "") -> ConfigRefusal? {
            Self.refusal(Self.text(Self.interface + "\n" + interface, Self.peer + "\n" + peer, Self.http))
        }

        // `%(` — в любом ключе, в том числе неизвестном приложению.
        #expect(refusal(interface: "Jc = %(MTU)s")?.kind == .interpolationInValue)
        #expect(refusal(interface: "Jc = %(MTU)s")?.section == .interface)
        #expect(refusal(peer: "AllowedIPs = 10.0.0.0/8, %(x")?.kind == .interpolationInValue)
        #expect(refusal(peer: "AllowedIPs = 10.0.0.0/8, %(x")?.section == .peer)
        // Ссылка на окружение — только в `PrivateKey`.
        #expect(refusal(interface: "Address6 = $WPM_FIXTURE_ADDRESS")?.kind == .environmentReferenceNotAllowed)
        #expect(refusal(peer: "PresharedKey = $WPM_FIXTURE_PSK")?.kind == .environmentReferenceNotAllowed)
        #expect(
            Self.refusal(Self.text("[Interface]\nPrivateKey = $WPM_FIXTURE_KEY", "[Peer]\nPublicKey = $WPM_FIXTURE_PUBLIC", Self.http))
                == ConfigRefusal(.environmentReferenceNotAllowed, file: Self.mainPath, section: .peer, key: .publicKey))
        #expect(
            Self.refusal(Self.text("[Interface]\nPrivateKey = $WIREPROXY_MANAGER_PRIVATE_KEY", Self.peer, Self.http))
                == ConfigRefusal(.reservedVariableName, file: Self.mainPath, section: .interface, key: .privateKey))
        // Остальные правила строк.
        #expect(refusal(interface: "PostUp = ip rule add; ip route add")?.kind == .commentInValue)
        #expect(refusal(peer: "AllowedIPs = 10.0.0.0/8\nAllowedIPs = 192.168.0.0/16")?.kind == .duplicateKey)
        #expect(refusal(interface: "MTU = \"1280\"")?.kind == .quotedValue)
        #expect(refusal(peer: "PersistentKeepalive =")?.kind == .emptyValue)
        // Повтор `TunnelDomains` допустим только у сервисов.
        #expect(refusal(interface: "TunnelDomains = a\nTunnelDomains = b")?.kind == .duplicateKey)
    }

    // MARK: - Что отклоняется: секции и состав

    @Test(arguments: ["[ http ]", "[http ]", "[ http]", "[http] extra", "[http", "[]", "[ht tp]", "[http]]", "[[http]", "[ht-tp]", "[http]x"])
    func wrongSectionHeaderIsRefused(header: String) {
        let refusal = Self.refusal(Self.text(Self.interface, Self.peer, header + "\nBindAddress = 127.0.0.1:18088"))
        #expect(refusal?.kind == .malformedSectionHeader)
        #expect(refusal?.file == Self.mainPath)
    }

    @Test(arguments: ["[STDIOTunnel]", "[stdiotunnel]", "[DEFAULT]", "[Default]", "[Unknown]", "[Interface2]", "[https]"])
    func unknownSectionIsRefused(header: String) {
        let refusal = Self.refusal(Self.text(Self.interface, Self.peer, Self.http, header + "\nKey = value"))
        #expect(refusal == ConfigRefusal(.unsupportedSection, file: Self.mainPath))
    }

    @Test func keyBeforeTheFirstSectionIsRefusedExceptWGConfig() {
        #expect(
            Self.refusal("Address = 10.200.0.2/32\n" + Self.text(Self.interface, Self.peer, Self.http))
                == ConfigRefusal(.keyOutsideSection, file: Self.mainPath))
        #expect(
            Self.refusal("BindAddress = 127.0.0.1:18088\n" + Self.text(Self.interface, Self.peer, Self.http))?.kind
                == .keyOutsideSection)
    }

    @Test func compositionOfSectionsIsChecked() {
        let socks = "[Socks5]\nBindAddress = 127.0.0.1:11080"
        let sni = "[SNI]\nBindAddress = 127.0.0.1:10443"

        #expect(Self.refusal(Self.text(Self.peer, Self.http)) == ConfigRefusal(.interfaceSectionCount, file: Self.mainPath))
        #expect(
            Self.refusal(Self.text(Self.interface, Self.interface, Self.peer, Self.http))
                == ConfigRefusal(.interfaceSectionCount, file: Self.mainPath))
        #expect(Self.refusal(Self.text(Self.interface, Self.http)) == ConfigRefusal(.missingPeer, file: Self.mainPath))
        #expect(Self.refusal(Self.text(Self.interface, Self.peer)) == ConfigRefusal(.missingProxy, file: Self.mainPath))
        #expect(Self.refusal(Self.text(Self.interface, Self.peer, sni)) == ConfigRefusal(.missingProxy, file: Self.mainPath))
        #expect(Self.refusal(Self.text(Self.interface, Self.peer, socks)) == nil)
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, Self.http, "[Resolve]\nResolveStrategy = ipv4", "[Resolve]\nResolveStrategy = ipv6"))
                == ConfigRefusal(.unsupportedSection, file: Self.mainPath, section: .resolve))
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, Self.http, "[Resolve]\nUnknown = ipv4"))
                == ConfigRefusal(.unsupportedKey, file: Self.mainPath, section: .resolve))
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, Self.http, "[TCPServerTunnel]\nListenPort = 80\nBindAddress = 127.0.0.1:80"))
                == ConfigRefusal(.unsupportedKey, file: Self.mainPath, section: .tcpServerTunnel, key: .bindAddress))
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, Self.http, "[SNI]\nBindAddress = 127.0.0.1:10443\nUsername = wpm-test"))
                == ConfigRefusal(.unsupportedKey, file: Self.mainPath, section: .sni, key: .username))
    }

    // MARK: - Обязательные ключи

    static let privateKeyLine = "PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE="
    static let publicKeyLine = "PublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE="
    static let clientTargetLine = "Target = 10.200.0.1:22"
    static let udpTargetLine = "Target = 10.200.0.1:53"
    static let serverTargetLine = "Target = 127.0.0.1:13000"
    static let listenPortLine = "ListenPort = 18080"

    /// Конфигурация с каждой секцией, где есть обязательный ключ; строка `omitting` в неё не входит.
    /// Та же конфигурация и те же шесть вариантов проверены на эталонной сборке в режиме `-n`.
    static func complete(omitting omitted: String? = nil) -> String {
        let lines = [
            "[Interface]", privateKeyLine, "Address = 10.200.0.2/32", "MTU = 1280", "",
            "[Peer]", publicKeyLine, "Endpoint = 127.0.0.1:51820", "AllowedIPs = 0.0.0.0/0", "",
            "[http]", "BindAddress = 127.0.0.1:18088", "",
            "[TCPClientTunnel]", "BindAddress = 127.0.0.1:12222", clientTargetLine, "",
            "[UDPProxyTunnel]", "BindAddress = 127.0.0.1:15353", udpTargetLine, "",
            "[TCPServerTunnel]", listenPortLine, serverTargetLine, "",
        ]
        return lines.filter { $0 != omitted }.joined(separator: "\n")
    }

    struct RequiredKeyCase: Sendable, CustomTestStringConvertible {
        var omitted: String
        var section: ConfigSection
        var key: ConfigKey
        var testDescription: String { "\(key) in \(section)" }
    }

    @Test(arguments: [
        RequiredKeyCase(omitted: privateKeyLine, section: .interface, key: .privateKey),
        RequiredKeyCase(omitted: publicKeyLine, section: .peer, key: .publicKey),
        RequiredKeyCase(omitted: clientTargetLine, section: .tcpClientTunnel, key: .target),
        RequiredKeyCase(omitted: udpTargetLine, section: .udpProxyTunnel, key: .target),
        RequiredKeyCase(omitted: serverTargetLine, section: .tcpServerTunnel, key: .target),
        RequiredKeyCase(omitted: listenPortLine, section: .tcpServerTunnel, key: .listenPort),
    ])
    func missingRequiredKeyIsRefusedWithItsSectionAndKey(testCase: RequiredKeyCase) {
        let text = Self.complete(omitting: testCase.omitted)
        #expect(!text.contains(testCase.omitted))

        // Один вид отказа для всех ключей: сообщение называет секцию и имя ключа.
        #expect(
            Self.refusal(text)
                == ConfigRefusal(.requiredKeyMissing, file: Self.mainPath, section: testCase.section, key: testCase.key))
    }

    @Test func configurationWithAllRequiredKeysIsAccepted() throws {
        let config = try Self.parse(Self.complete())
        #expect(config.services.map(\.kind) == [.http, .tcpClientTunnel, .udpProxyTunnel, .tcpServerTunnel])

        // Имя ключа сравнивается без учёта регистра; `PrivateKey` ссылкой на окружение — тоже на месте.
        let otherCase = Self.complete()
            .replacingOccurrences(of: "PrivateKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE=", with: "privatekey = $WPM_FIXTURE_PRIVATE_KEY")
            .replacingOccurrences(of: "PublicKey", with: "PUBLICKEY").replacingOccurrences(of: "Target", with: "target")
            .replacingOccurrences(of: "ListenPort", with: "listenport")
        #expect(Self.refusal(otherCase) == nil)
        // Секции без обязательных ключей, кроме адреса: `[http]`, `[Socks5]`, `[SNI]`, `[Resolve]`.
        #expect(
            Self.refusal(
                Self.text(
                    Self.interface, Self.peer, Self.http, "[Socks5]\nBindAddress = 127.0.0.1:11080", "[SNI]\nBindAddress = 127.0.0.1:10443",
                    "[Resolve]\nResolveStrategy = ipv4")) == nil)
    }

    @Test func requiredKeyIsCheckedInEverySectionOfItsKind() {
        // Второй `[Peer]` без ключа; отказ называет связанный файл, если секция из него.
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, "[Peer]\nEndpoint = 127.0.0.1:51821", Self.http))
                == ConfigRefusal(.requiredKeyMissing, file: Self.mainPath, section: .peer, key: .publicKey))
        #expect(
            Self.refusal("WGConfig = wg.ini\n\n" + Self.services, linked: Self.text("[Interface]\nAddress = 10.200.0.2/32", Self.peer))
                == ConfigRefusal(.requiredKeyMissing, file: Self.linkedPath, section: .interface, key: .privateKey))
        // Секция туннеля без адреса и без цели: отсутствие `BindAddress` остаётся своим видом отказа.
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, Self.http, "[UDPProxyTunnel]\nInactivityTimeout = 30"))
                == ConfigRefusal(.bindAddressMissing, file: Self.mainPath, section: .udpProxyTunnel))
        // В `[TCPServerTunnel]` без обоих ключей назван первый по перечню контракта.
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, Self.http, "[TCPServerTunnel]"))
                == ConfigRefusal(.requiredKeyMissing, file: Self.mainPath, section: .tcpServerTunnel, key: .listenPort))
    }

    @Test func missingRequiredKeyHasOneMessageTemplate() {
        let refusals = [
            ConfigRefusal(.requiredKeyMissing, file: Self.mainPath, section: .interface, key: .privateKey),
            ConfigRefusal(.requiredKeyMissing, file: Self.mainPath, section: .tcpServerTunnel, key: .listenPort),
        ]
        #expect(
            refusals.map { MessageCatalogue.text(for: $0.message) } == [
                "Configuration refused: required key is missing. File: /Users/tester/wireproxy/proxy.ini. Section: [Interface]. Key: PrivateKey.",
                "Configuration refused: required key is missing. File: /Users/tester/wireproxy/proxy.ini. Section: [TCPServerTunnel]. Key: ListenPort.",
            ])
    }

    // MARK: - Адрес прослушивания

    @Test(arguments: [ConfigSection.http, .socks5, .sni, .tcpClientTunnel, .udpProxyTunnel])
    func bindAddressIsRequiredInEverySectionOfALocalService(section: ConfigSection) {
        let names: [ConfigSection: String] = [
            .http: "http", .socks5: "Socks5", .sni: "SNI", .tcpClientTunnel: "TCPClientTunnel", .udpProxyTunnel: "UDPProxyTunnel",
        ]
        let body = section == .tcpClientTunnel || section == .udpProxyTunnel ? "Target = 10.200.0.1:53" : "LogDomains = true"
        let refusal = Self.refusal(Self.text(Self.interface, Self.peer, Self.http, "[\(names[section]!)]\n\(body)", Self.http))

        #expect(refusal == ConfigRefusal(.bindAddressMissing, file: Self.mainPath, section: section))
    }

    @Test func bindAddressOutsideLoopbackIsRefusedWithTheAddress() {
        let endpoint = IPAddress("0.0.0.0").map { SocketEndpoint(address: $0, port: 11080) }
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, Self.http, "[Socks5]\nBindAddress = 0.0.0.0:11080"))
                == ConfigRefusal(.bindAddressNotAllowed, file: Self.mainPath, section: .socks5, key: .bindAddress, endpoint: endpoint))
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, "[http]\nBindAddress = localhost:18088"))
                == ConfigRefusal(.bindAddressNotAllowed, file: Self.mainPath, section: .http, key: .bindAddress))
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, "[http]\nBindAddress = 127.0.0.1:0"))
                == ConfigRefusal(.bindAddressMalformed, file: Self.mainPath, section: .http, key: .bindAddress))
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, "[UDPProxyTunnel]\nBindAddress = [::ffff:127.0.0.1]:53\nTarget = 10.200.0.1:53"))
                == ConfigRefusal(.bindAddressMalformed, file: Self.mainPath, section: .udpProxyTunnel, key: .bindAddress))
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, "[http]\nBindAddress = $WPM_FIXTURE_BIND_ADDRESS"))
                == ConfigRefusal(.environmentReferenceNotAllowed, file: Self.mainPath, section: .http, key: .bindAddress))
        #expect(
            Self.refusal(Self.text(Self.interface, Self.peer, Self.http, "[TCPClientTunnel]\nBindAddress = 127.0.0.1:12222\nTarget = $WPM_TARGET"))
                == ConfigRefusal(.environmentReferenceNotAllowed, file: Self.mainPath, section: .tcpClientTunnel, key: .target))
    }

    @Test func listenPortOfTheInterfaceIsNotAListenAddress() throws {
        // Порт транспортного сокета туннеля: правила адресов к нему не применяются (FR-017).
        let config = try Self.parse(Self.text(Self.interface + "\nListenPort = 0", Self.peer, Self.http))
        #expect(config.interface.bindAddress == nil)
        #expect(config.interface.entries.last?.value == .literal("0"))
    }

    // MARK: - Связанный файл

    static let services = "[http]\nBindAddress = 127.0.0.1:18088\n\n[Socks5]\nBindAddress = 127.0.0.1:11080\n"
    static let wireguard = text(interface, peer)

    @Test func linkedFileGivesInterfaceAndPeer() throws {
        let main = try ConfigSubsetParser.parse(Data(("WGConfig = wg.ini\n\n" + Self.services).utf8), path: Self.mainPath)
        #expect(main.linkedFile == "wg.ini")
        // Имя без каталога ищется в каталоге основного файла.
        #expect(ConfigSubsetParser.linkedFilePath(for: main) == Self.linkedPath)

        let config = try Self.parse("wgconfig = wg.ini\n\n" + Self.services, linked: Self.wireguard)
        #expect(config.interface.file == Self.linkedPath)
        #expect(config.interface.entries.map(\.name) == ["PrivateKey", "Address"])
        #expect(config.peers.map(\.file) == [Self.linkedPath])
        #expect(config.services.map(\.kind) == [.http, .socks5])
        #expect(config.services.map(\.file) == [Self.mainPath, Self.mainPath])

        let absolute = try ConfigSubsetParser.parse(Data(("WGConfig = /etc/wireguard/wg0.ini\n\n" + Self.services).utf8), path: Self.mainPath)
        #expect(ConfigSubsetParser.linkedFilePath(for: absolute) == "/etc/wireguard/wg0.ini")
        let none = try ConfigSubsetParser.parse(Data(Self.text(Self.interface, Self.peer, Self.http).utf8), path: Self.mainPath)
        #expect(none.linkedFile == nil)
        #expect(ConfigSubsetParser.linkedFilePath(for: none) == nil)
    }

    @Test(arguments: [
        ("WGConfig = sub/wg.ini", ConfigRefusalKind.invalidLinkedFile),
        ("WGConfig = ./wg.ini", .invalidLinkedFile),
        ("WGConfig = ../wg.ini", .invalidLinkedFile),
        ("WGConfig = $WPM_FIXTURE_WG", .environmentReferenceNotAllowed),
        ("WGConfig = wg.ini\nWGConfig = wg2.ini", .duplicateKey),
        ("WGConfig = %(home)s/wg.ini", .interpolationInValue),
        ("WGConfig = \"wg.ini\"", .quotedValue),
        ("WGConfig =", .emptyValue),
    ])
    func wrongValueOfWGConfigIsRefused(line: String, kind: ConfigRefusalKind) {
        #expect(Self.refusal(line + "\n\n" + Self.services, linked: Self.wireguard) == ConfigRefusal(kind, file: Self.mainPath, key: .wgConfig))
    }

    @Test func mainFileWithALinkedFileMustNotHaveInterfaceOrPeer() {
        #expect(
            Self.refusal("WGConfig = wg.ini\n\n" + Self.interface + "\n\n" + Self.services, linked: Self.wireguard)
                == ConfigRefusal(.invalidLinkedFile, file: Self.mainPath, section: .interface, key: .wgConfig))
        #expect(
            Self.refusal("WGConfig = wg.ini\n\n" + Self.peer + "\n\n" + Self.services, linked: Self.wireguard)
                == ConfigRefusal(.invalidLinkedFile, file: Self.mainPath, section: .peer, key: .wgConfig))
    }

    @Test func linkedFileHoldsOnlyInterfaceAndPeer() {
        func refusal(linked: String) -> ConfigRefusal? { Self.refusal("WGConfig = wg.ini\n\n" + Self.services, linked: linked) }

        #expect(refusal(linked: Self.wireguard + "\n" + Self.http) == ConfigRefusal(.invalidLinkedFile, file: Self.linkedPath, section: .http))
        #expect(
            refusal(linked: Self.wireguard + "\n[Resolve]\nResolveStrategy = ipv4")
                == ConfigRefusal(.invalidLinkedFile, file: Self.linkedPath, section: .resolve))
        #expect(refusal(linked: Self.wireguard + "\n[Unknown]\nA = b") == ConfigRefusal(.unsupportedSection, file: Self.linkedPath))
        // Ключ до первой секции связанного файла, включая `WGConfig`.
        #expect(refusal(linked: "WGConfig = other.ini\n" + Self.wireguard) == ConfigRefusal(.keyOutsideSection, file: Self.linkedPath, key: .wgConfig))
        // Те же проверки, что для основного файла; отказ называет связанный файл.
        #expect(refusal(linked: Self.interface) == ConfigRefusal(.missingPeer, file: Self.linkedPath))
        #expect(refusal(linked: Self.peer) == ConfigRefusal(.interfaceSectionCount, file: Self.linkedPath))
        #expect(
            refusal(linked: Self.text(Self.interface + "\nJc = %(Jmin)s", Self.peer))
                == ConfigRefusal(.interpolationInValue, file: Self.linkedPath, section: .interface))
        #expect(
            refusal(linked: Self.text(Self.interface, Self.peer + "\nPersistentKeepalive = \"25\""))
                == ConfigRefusal(.quotedValue, file: Self.linkedPath, section: .peer))
    }

    @Test func wgConfigInsideAnySectionIsRefused() {
        // Ключ `WGConfig` допустим только до первой секции основного файла.
        func kind(_ text: String, mode: ConfigSubsetParser.Mode = .userFile) -> ConfigRefusal? {
            do throws(ConfigRefusal) {
                _ = try ConfigSubsetParser.parse(Data(text.utf8), path: Self.mainPath, mode: mode)
                return nil
            } catch {
                return error
            }
        }

        #expect(
            kind(Self.interface + "\nWGConfig = wg.ini\n")
                == ConfigRefusal(.unsupportedKey, file: Self.mainPath, section: .interface, key: .wgConfig))
        #expect(
            kind(Self.interface + "\n" + Self.peer + "\nwgconfig = /etc/wireguard/wg0.ini\n")
                == ConfigRefusal(.unsupportedKey, file: Self.mainPath, section: .peer, key: .wgConfig))
        #expect(
            kind(Self.http + "\nWGConfig = wg.ini\n")
                == ConfigRefusal(.unsupportedKey, file: Self.mainPath, section: .http, key: .wgConfig))
        // То же в связанном файле и в собственном снимке приложения.
        #expect(
            kind(Self.interface + "\nWGCONFIG = other.ini\n", mode: .linkedFile)
                == ConfigRefusal(.unsupportedKey, file: Self.mainPath, section: .interface, key: .wgConfig))
        #expect(
            kind(Self.interface + "\nWGConfig = wg.ini\n", mode: .snapshot)
                == ConfigRefusal(.unsupportedKey, file: Self.mainPath, section: .interface, key: .wgConfig))
        // До первой секции основного файла ключ по-прежнему принимается.
        #expect(kind("WGConfig = wg.ini\n" + Self.http + "\n") == nil)
    }

    // MARK: - Файлы каталога Tests/Fixtures

    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures", isDirectory: true)

    static func fixture(_ name: String) throws -> String {
        try String(contentsOf: fixtures.appendingPathComponent(name), encoding: .utf8)
    }

    @Test(arguments: [
        ("refused-quoted-value.ini", ConfigRefusalKind.quotedValue),
        ("refused-comment-in-value.ini", .commentInValue),
        ("refused-line-continuation.ini", .lineContinuation),
        ("refused-malformed-line.ini", .malformedLine),
        ("refused-empty-value.ini", .emptyValue),
        ("refused-malformed-section-header.ini", .malformedSectionHeader),
        ("refused-duplicate-key.ini", .duplicateKey),
        ("refused-invalid-character.ini", .invalidCharacter),
        ("refused-key-outside-section.ini", .keyOutsideSection),
        ("refused-interpolation.ini", .interpolationInValue),
        ("refused-unsupported-section.ini", .unsupportedSection),
        ("refused-unsupported-key.ini", .unsupportedKey),
        ("refused-required-key-missing.ini", .requiredKeyMissing),
        ("refused-no-interface.ini", .interfaceSectionCount),
        ("refused-two-interfaces.ini", .interfaceSectionCount),
        ("refused-no-peer.ini", .missingPeer),
        ("refused-no-proxy.ini", .missingProxy),
        ("refused-bind-address-missing.ini", .bindAddressMissing),
        ("refused-bind-address-not-loopback.ini", .bindAddressNotAllowed),
        ("refused-bind-address-malformed.ini", .bindAddressMalformed),
        ("refused-env-reference-not-allowed.ini", .environmentReferenceNotAllowed),
        ("refused-reserved-variable-name.ini", .reservedVariableName),
    ])
    func refusedFixtureGivesItsKind(name: String, kind: ConfigRefusalKind) throws {
        #expect(Self.refusal(try Self.fixture(name))?.kind == kind)
    }

    @Test func linkedFixturesAreCombined() throws {
        #expect(
            Self.refusal(try Self.fixture("refused-linked-file-invalid.ini"), linked: try Self.fixture("valid-linked-wg.ini"))?.kind
                == .invalidLinkedFile)
        let config = try Self.parse(try Self.fixture("valid-linked.ini"), linked: try Self.fixture("valid-linked-wg.ini"))
        #expect(config.services.map(\.kind) == [.http, .socks5])
        #expect(config.peers.count == 1)
    }

    @Test(arguments: ["valid-single-proxy.ini", "valid-http-socks5.ini", "valid-env-references.ini", "refused-variable-not-set.ini"])
    func fixtureWithinTheSubsetIsParsed(name: String) throws {
        // Значение переменных разбор не читает: отказ «переменная не задана» даёт построение окружения.
        #expect(Self.refusal(try Self.fixture(name)) == nil)
    }

    // MARK: - Сообщение об отказе

    @Test func refusalBecomesAMessageWithoutConfigurationContent() {
        let refusal = Self.refusal(Self.withHTTP("Password = \"wpm-test-secret-7c1e\""))
        let message = refusal.map { MessageCatalogue.text(for: $0.message) }

        #expect(message == "Configuration refused: quoted value. File: /Users/tester/wireproxy/proxy.ini. Section: [http]. Key: Password.")
        #expect(message?.contains("wpm-test-secret-7c1e") == false)

        let file = ConfigRefusal(.hasACL, file: "/Users/tester/wireproxy/proxy.ini")
        #expect(ConfigRefusal(.hasACL, file: "/Users/tester/wireproxy/proxy.ini") == file)
        #expect(ConfigRefusal(ConfigFileFailure.hasACL, file: "/Users/tester/wireproxy/proxy.ini") == file)
        #expect(MessageCatalogue.text(for: file.message) == "Configuration refused: file has an access control list. File: /Users/tester/wireproxy/proxy.ini.")
        // Путь не полный: сообщение общее, без полей.
        #expect(MessageCatalogue.text(for: ConfigRefusal(.tooLarge, file: "proxy.ini").message) == "Configuration refused: file is too large.")
    }
}
