import Foundation
import Testing
import TestSupport

/// Утилита `wpm-config-check` (R-03, quickstart.md): проверяет конфигурацию и
/// не выводит её содержимого.
@Suite struct ConfigCheckToolTests {
    struct Run {
        var status: Int32
        var output: String
        var errors: String
    }

    static let privateKey = "d2lyZXByb3h5LW1hbmFnZXItdGVzdC1rZXktMDAwMDE="
    static let wireguard = "[Interface]\nPrivateKey = \(privateKey)\nAddress = 10.200.0.2/32\n\n[Peer]\nPublicKey = d2lyZXByb3h5LW1hbmFnZXItdGVzdC1wdWJrZXktMDE=\nEndpoint = 127.0.0.1:51820\n\n"

    static func run(_ arguments: [String], environment: [String: String] = [:], directory: URL? = nil) throws -> Run {
        let process = Process()
        process.executableURL = try FakeWireproxyInstallation.builtProductURL(named: "wpm-config-check")
        process.arguments = arguments
        process.environment = environment
        if let directory { process.currentDirectoryURL = directory }
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Run(
            status: process.terminationStatus, output: String(decoding: outputData, as: UTF8.self),
            errors: String(decoding: errorData, as: UTF8.self))
    }

    /// Файл конфигурации во временном каталоге с режимом 0600.
    static func file(_ name: String, _ text: String, in directory: TemporaryDirectory, mode: Int = 0o600) throws -> String {
        let url = directory.url.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url.path
    }

    @Test func acceptedConfigurationIsReportedWithoutItsContent() throws {
        let directory = try TemporaryDirectory()
        let path = try Self.file(
            "proxy.ini", Self.wireguard + "[http]\nBindAddress = 127.0.0.1:18088\nUsername = wpm-test-user\nPassword = wpm-test-secret-4b7d\n",
            in: directory)

        let run = try Self.run([path])

        #expect(run.status == 0)
        #expect(run.output == "configuration accepted\n")
        #expect(run.errors.isEmpty)
    }

    @Test func refusalPrintsItsKindAndTheFileNameOnly() throws {
        let directory = try TemporaryDirectory()
        let path = try Self.file(
            "proxy.ini", Self.wireguard + "[http]\nBindAddress = 127.0.0.1:18088\nUsername = wpm-test-user\nPassword = \"wpm-test-secret-4b7d\"\n",
            in: directory)

        let run = try Self.run([path])

        #expect(run.status == 1)
        #expect(run.output == "Configuration refused: quoted value. File: \(path). Section: [http]. Key: Password.\n")
        // Содержимого конфигурации в выводе нет.
        for secret in ["wpm-test-secret-4b7d", "wpm-test-user", Self.privateKey, "10.200.0.2"] {
            #expect(!run.output.contains(secret) && !run.errors.contains(secret))
        }
    }

    @Test func refusalOfTheFileItselfIsReported() throws {
        let directory = try TemporaryDirectory()
        let open = try Self.file("open.ini", Self.wireguard + "[http]\nBindAddress = 127.0.0.1:18088\n", in: directory, mode: 0o644)
        let missing = directory.url.appendingPathComponent("missing.ini").path

        let openRun = try Self.run([open])
        #expect(openRun.status == 1)
        #expect(openRun.output == "Configuration refused: file is accessible by group or others. File: \(open).\n")
        let missingRun = try Self.run([missing])
        #expect(missingRun.status == 1)
        #expect(missingRun.output == "Configuration refused: file is missing or cannot be read. File: \(missing).\n")
    }

    @Test func linkedFileIsCheckedAndNamedInTheRefusal() throws {
        let directory = try TemporaryDirectory()
        let main = try Self.file("proxy.ini", "WGConfig = wg.ini\n\n[Socks5]\nBindAddress = 127.0.0.1:11080\n", in: directory)
        let linked = try Self.file("wg.ini", Self.wireguard + "[Peer]\nPublicKey = cHVibGlj\nPresharedKey = wpm;test\n", in: directory)

        let refused = try Self.run([main])
        #expect(refused.status == 1)
        #expect(refused.output == "Configuration refused: comment character in value. File: \(linked). Section: [Peer].\n")

        _ = try Self.file("wg.ini", Self.wireguard, in: directory)
        #expect(try Self.run([main]).output == "configuration accepted\n")
    }

    @Test func environmentReferencesUseTheEnvironmentOfTheTool() throws {
        let directory = try TemporaryDirectory()
        let path = try Self.file(
            "proxy.ini", Self.wireguard + "[http]\nBindAddress = 127.0.0.1:18088\nPassword = $WPM_FIXTURE_HTTP_PASSWORD\n", in: directory)

        let unset = try Self.run([path])
        #expect(unset.status == 1)
        #expect(unset.output == "Configuration refused: environment variable is not set or empty. File: \(path). Section: [http]. Key: Password.\n")

        let set = try Self.run([path], environment: ["WPM_FIXTURE_HTTP_PASSWORD": "wpm-test-secret-9a1c"])
        #expect(set.status == 0)
        #expect(set.output == "configuration accepted\n")
        let sockets = try Self.run(["--sockets", path], environment: ["WPM_FIXTURE_HTTP_PASSWORD": "wpm-test-secret-9a1c"])
        #expect(!sockets.output.contains("wpm-test-secret-9a1c"))
    }

    @Test func socketsModePrintsOnlySectionKindsAddressesAndPorts() throws {
        let directory = try TemporaryDirectory()
        let path = try Self.file(
            "proxy.ini",
            Self.wireguard
                + "[http]\nBindAddress = 127.0.0.1:18088\nUsername = wpm-test-user\nPassword = wpm-test-secret-4b7d\n\n"
                + "[Socks5]\nBindAddress = [::1]:11080\n\n[SNI]\nBindAddress = 127.0.0.1:10443\n\n"
                + "[TCPClientTunnel]\nBindAddress = 127.0.0.1:12222\nTarget = 10.200.0.1:22\n\n"
                + "[UDPProxyTunnel]\nBindAddress = 127.0.0.1:15353\nTarget = 10.200.0.1:53\n\n"
                + "[TCPServerTunnel]\nListenPort = 8080\nTarget = 127.0.0.1:3000\n",
            in: directory)

        let run = try Self.run(["--sockets", path])

        #expect(run.status == 0)
        #expect(
            run.output == """
                http tcp 127.0.0.1 18088
                socks5 tcp ::1 11080
                sni tcp 127.0.0.1 10443
                tcpClientTunnel tcp 127.0.0.1 12222
                udpProxyTunnel udp 127.0.0.1 15353

                """)
        #expect(run.errors.isEmpty)

        // При отказе режим печатает тот же вид отказа, а не адреса.
        let refused = try Self.file("refused.ini", Self.wireguard + "[http]\nBindAddress = 0.0.0.0:18088\n", in: directory)
        let refusedRun = try Self.run(["--sockets", refused])
        #expect(refusedRun.status == 1)
        #expect(refusedRun.output == "Configuration refused: BindAddress is not a loopback address. File: \(refused). Section: [http]. Key: BindAddress. Address: 0.0.0.0:18088.\n")
    }

    @Test func missingRequiredKeyIsReportedWithItsSectionAndKey() throws {
        // Эталонная сборка в режиме `-n` такую конфигурацию принимает: отказ даёт приложение.
        let directory = try TemporaryDirectory()
        let path = try Self.file(
            "proxy.ini", Self.wireguard + "[http]\nBindAddress = 127.0.0.1:18088\n\n[TCPClientTunnel]\nBindAddress = 127.0.0.1:12222\n",
            in: directory)

        let run = try Self.run([path])

        #expect(run.status == 1)
        #expect(run.output == "Configuration refused: required key is missing. File: \(path). Section: [TCPClientTunnel]. Key: Target.\n")
    }

    @Test func relativePathIsTakenFromTheWorkingDirectory() throws {
        let directory = try TemporaryDirectory()
        _ = try Self.file("proxy.ini", Self.wireguard + "[http]\nBindAddress = 127.0.0.1:18088\nUnknown = value\n", in: directory)

        let run = try Self.run(["proxy.ini"], directory: directory.url)

        #expect(run.status == 1)
        #expect(run.output.hasPrefix("Configuration refused: unsupported key. File: /"))
        #expect(run.output.hasSuffix("/proxy.ini. Section: [http].\n"))
    }

    @Test(arguments: [[], ["--sockets"], ["a.ini", "b.ini"], ["--unknown", "a.ini"], ["--sockets", "a.ini", "b.ini"]])
    func wrongArgumentsPrintTheUsage(arguments: [String]) throws {
        let run = try Self.run(arguments)

        #expect(run.status == 64)
        #expect(run.output.isEmpty)
        #expect(run.errors == "usage: wpm-config-check [--sockets] <configuration file>\n")
    }
}
