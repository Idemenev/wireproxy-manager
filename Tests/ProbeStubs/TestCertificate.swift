import Foundation
import Security

/// Тестовый сертификат целевой заглушки (R-12). Создаётся системной утилитой
/// `openssl` во временном каталоге; ключей в репозитории нет. Личность
/// сервера загружается только в память: связка ключей пользователя не меняется.
public struct TestCertificate: @unchecked Sendable {
    public struct Failure: Error {
        public var step: String
    }

    /// Имя, которого в сертификате нет: по нему проверяется сверка имени узла.
    /// Имя из зоны `.invalid` не разрешается нигде; к цели приводит заглушка прокси.
    public static let foreignName = "other.wpm-test.invalid"

    /// Корневой сертификат (DER): ему доверяет проба в тестах.
    public let rootDER: Data
    /// Сертификат и ключ сервера для `localhost`, `127.0.0.1` и `::1`.
    public let identity: SecIdentity

    /// Сертификат, общий для тестов процесса, и второй — от другого корня:
    /// «неверный сертификат» для пробы, которая доверяет только первому.
    public static let trusted = Result { try TestCertificate() }
    public static let untrusted = Result { try TestCertificate() }

    public init() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wpm-cert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = """
            [req]
            distinguished_name = dn
            prompt = no
            [dn]
            CN = Wireproxy Manager Test
            [v3_ca]
            basicConstraints = critical,CA:TRUE
            keyUsage = critical,keyCertSign,cRLSign
            subjectKeyIdentifier = hash
            [v3_leaf]
            basicConstraints = CA:FALSE
            keyUsage = critical,digitalSignature,keyEncipherment
            extendedKeyUsage = serverAuth
            subjectAltName = DNS:localhost,IP:127.0.0.1,IP:::1

            """
        try Data(config.utf8).write(to: directory.appendingPathComponent("openssl.cnf"))
        let password = "wpm-test-p12"
        let steps: [[String]] = [
            [
                "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem", "-days", "30",
                "-subj", "/CN=Wireproxy Manager Test Root", "-config", "openssl.cnf", "-extensions", "v3_ca",
            ],
            ["req", "-newkey", "rsa:2048", "-nodes", "-keyout", "leaf.key", "-out", "leaf.csr", "-subj", "/CN=localhost", "-config", "openssl.cnf"],
            [
                "x509", "-req", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial", "-out", "leaf.pem",
                "-days", "30", "-extfile", "openssl.cnf", "-extensions", "v3_leaf",
            ],
            ["pkcs12", "-export", "-inkey", "leaf.key", "-in", "leaf.pem", "-out", "leaf.p12", "-passout", "pass:\(password)"],
            ["x509", "-in", "ca.pem", "-outform", "der", "-out", "ca.der"],
        ]
        for arguments in steps {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Failure(step: arguments[0]) }
        }
        rootDER = try Data(contentsOf: directory.appendingPathComponent("ca.der"))
        let archive = try Data(contentsOf: directory.appendingPathComponent("leaf.p12"))
        var items: CFArray?
        // Только в память: в связку ключей пользователя ничего не попадает.
        let options = [kSecImportExportPassphrase: password, kSecImportToMemoryOnly: true] as [CFString: Any]
        guard SecPKCS12Import(archive as CFData, options as CFDictionary, &items) == errSecSuccess,
            let first = (items as? [[CFString: Any]])?.first, let value = first[kSecImportItemIdentity]
        else { throw Failure(step: "import") }
        identity = value as! SecIdentity
    }
}
