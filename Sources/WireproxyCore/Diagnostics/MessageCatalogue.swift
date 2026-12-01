/// Каталог текстов собственных сообщений приложения (R-26, contracts/ui.md).
/// Единственное место, где сообщение превращается в текст. Тексты — на
/// английском языке (FR-045).
public enum MessageCatalogue {
    public static func text(for message: DiagnosticMessage) -> String {
        switch message {
        case .connectivityCheckFailed(let reason, let details):
            guard let details else { return text(for: reason) }
            var result = "\(text(for: details.proxy)): \(text(for: reason))."
            if let target = details.target {
                result += " Check target: \(target.host.text):\(target.port)."
            }
            return result + suffix(error: details.error)

        case .launchFailed(let details):
            return "Launch failed." + suffix(details)

        case .processCrashed(let cause):
            switch cause {
            case .none: return "Process exited for an unknown reason."
            case .exitCode(let code): return "Process exited with code \(code)."
            case .signal(let signal): return "Process terminated by signal \(signal)."
            }

        case .stopFailed:
            return "Stop failed"

        case .previousProcessUnverifiable:
            return "Previous wireproxy process cannot be verified."

        case .singleInstanceCheckFailed(let details):
            let general = "Wireproxy Manager cannot start: single-instance check failed."
            guard let details else { return general }
            return general + suffix(file: details.lockFile) + suffix(error: details.error)

        case .proxyCredentialsNotRecovered(let proxy):
            let general = "Proxy credentials could not be recovered. Restart wireproxy to resume connection checks."
            guard let proxy else { return general }
            return "\(text(for: proxy)): \(general)"

        case .proxyAddressUnavailable(let endpoints):
            guard !endpoints.isEmpty else { return "Proxy address unavailable" }
            return "Proxy address unavailable: " + endpoints.map(text(for:)).joined(separator: ", ")

        case .configurationRefused(let kind, let details):
            var result = "Configuration refused: \(text(for: kind))."
            guard let details else { return result }
            result += suffix(file: details.file)
            if let section = details.section {
                result += " Section: [\(name(of: section))]."
            }
            if let key = details.key {
                result += " Key: \(name(of: key))."
            }
            if let endpoint = details.endpoint {
                result += " Address: \(text(for: endpoint))."
            }
            return result

        case .configurationValidated:
            return "Configuration validated"

        case .configurationRejected(let details):
            let general = "Configuration rejected by wireproxy."
            guard let details else { return general }
            switch details.cause {
            case .exitCode(let code): return general + suffix(file: details.configFile) + " Exit code: \(code)."
            case .signal(let signal): return general + suffix(file: details.configFile) + " Signal: \(signal)."
            }

        case .configurationCheckTimedOut(let configFile):
            return "Configuration check timed out." + (configFile.map(suffix(file:)) ?? "")

        case .configurationCheckNotStarted(let details):
            return "Configuration check failed to start." + suffix(details)

        case .outputBufferSmallerThanRequested:
            return "Process output buffer is smaller than requested."
        }
    }

    /// Причина неудачной проверки соединения (FR-024).
    public static func text(for reason: CheckFailureReason) -> String {
        switch reason {
        case .connectionFailed: "Connection failed"
        case .timedOut: "Connection timed out"
        case .unexpectedResponse: "Unexpected response"
        case .tlsError: "TLS error"
        }
    }

    static func text(for kind: ConfigRefusalKind) -> String {
        switch kind {
        case .fileMissingOrUnreadable: "file is missing or cannot be read"
        case .notRegularFile: "not a regular file"
        case .foreignOwner: "file is owned by another user"
        case .accessibleByGroupOrOthers: "file is accessible by group or others"
        case .hasACL: "file has an access control list"
        case .tooLarge: "file is too large"
        case .changedWhileReading: "file changed while being read"
        case .changedAfterCheckRepeatedly: "file kept changing after validation"
        case .quotedValue: "quoted value"
        case .commentInValue: "comment character in value"
        case .lineContinuation: "line continuation"
        case .malformedLine: "malformed line"
        case .emptyValue: "empty value"
        case .malformedSectionHeader: "malformed section header"
        case .duplicateKey: "duplicate key"
        case .invalidCharacter: "invalid character"
        case .keyOutsideSection: "key outside of a section"
        case .interpolationInValue: "interpolation sequence in value"
        case .unsupportedSection: "unsupported section"
        case .unsupportedKey: "unsupported key"
        case .interfaceSectionCount: "exactly one [Interface] section is required"
        case .missingPeer: "no [Peer] section"
        case .missingProxy: "no [http] or [Socks5] section"
        case .invalidLinkedFile: "invalid linked WGConfig file"
        case .bindAddressMissing: "BindAddress is missing"
        case .bindAddressNotAllowed: "BindAddress is not a loopback address"
        case .bindAddressMalformed: "malformed BindAddress"
        case .environmentReferenceNotAllowed: "environment reference is not allowed here"
        case .reservedVariableName: "reserved environment variable name"
        case .variableNotSet: "environment variable is not set or empty"
        }
    }

    static func name(of section: ConfigSection) -> String {
        switch section {
        case .interface: "Interface"
        case .peer: "Peer"
        case .socks5: "Socks5"
        case .http: "http"
        case .sni: "SNI"
        case .tcpClientTunnel: "TCPClientTunnel"
        case .udpProxyTunnel: "UDPProxyTunnel"
        case .tcpServerTunnel: "TCPServerTunnel"
        case .resolve: "Resolve"
        }
    }

    static func name(of key: ConfigKey) -> String {
        switch key {
        case .wgConfig: "WGConfig"
        case .privateKey: "PrivateKey"
        case .publicKey: "PublicKey"
        case .bindAddress: "BindAddress"
        case .username: "Username"
        case .password: "Password"
        case .tunnelDomains: "TunnelDomains"
        case .logDomains: "LogDomains"
        case .target: "Target"
        case .inactivityTimeout: "InactivityTimeout"
        case .listenPort: "ListenPort"
        case .resolveStrategy: "ResolveStrategy"
        case .certFile: "CertFile"
        case .keyFile: "KeyFile"
        }
    }

    static func name(of category: SystemErrorCategory) -> String {
        switch category {
        case .posix: "POSIX"
        case .cocoa: "Cocoa"
        case .mach: "Mach"
        case .osStatus: "OSStatus"
        case .urlLoading: "URL"
        }
    }

    static func text(for endpoint: SocketEndpoint) -> String {
        endpoint.address.text.contains(":")
            ? "[\(endpoint.address.text)]:\(endpoint.port)"
            : "\(endpoint.address.text):\(endpoint.port)"
    }

    static func text(for proxy: ProxyReference) -> String {
        switch proxy.kind {
        case .http: "HTTP proxy \(text(for: proxy.endpoint))"
        case .socks5: "SOCKS5 proxy \(text(for: proxy.endpoint))"
        }
    }

    private static func suffix(file: FilePath) -> String {
        " File: \(file.text)."
    }

    private static func suffix(error: SystemErrorInfo?) -> String {
        guard let error else { return "" }
        return " Error: \(name(of: error.category)) \(error.code)."
    }

    private static func suffix(_ details: LaunchFailureDetails?) -> String {
        guard let details else { return "" }
        return suffix(file: details.executable) + suffix(error: details.error)
    }
}
