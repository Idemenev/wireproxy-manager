/// Подготовка конфигурации к запуску (R-03, FR-064): чтение файлов, разбор,
/// канонический снимок и сверка файлов перед запуском. Снимок существует
/// только в памяти; файлы открываются только на чтение.
public struct ConfigPreparation: Sendable {
    /// Сколько раз подряд снимок строится заново из-за изменившихся файлов.
    public static let attempts = 3

    public enum Outcome: Sendable, Equatable {
        /// Снимок прошёл проверки вызывающей стороны, файлы с тех пор не менялись.
        case ready(ConfigSnapshot)
        case refused(ConfigRefusal)
        /// Проверки вызывающей стороны снимок не приняли.
        case stopped
    }

    private let reader: any ConfigFileReader
    private let environment: @Sendable () -> [String: String]

    /// `environment` даёт окружение приложения; вызывается один раз на каждый снимок.
    public init(reader: any ConfigFileReader, environment: @escaping @Sendable () -> [String: String]) {
        self.reader = reader
        self.environment = environment
    }

    /// Шаги 1 — 2 последовательности запуска: чтение, разбор, снимок и окружение.
    public func snapshot(configPath: String) -> Result<ConfigSnapshot, ConfigRefusal> {
        do throws(ConfigRefusal) {
            let mainContent = try content(of: configPath)
            let main = try ConfigSubsetParser.parse(mainContent.data, path: configPath)
            var sources = [ConfigSource(mainContent)]
            var linked: ParsedConfigFile?
            if let linkedPath = ConfigSubsetParser.linkedFilePath(for: main) {
                let linkedContent = try content(of: linkedPath)
                linked = try ConfigSubsetParser.parse(linkedContent.data, path: linkedPath, mode: .linkedFile)
                sources.append(ConfigSource(linkedContent))
            }
            let config = try ConfigSubsetParser.combine(main: main, linked: linked)
            return .success(try ConfigSnapshot.build(config, sources: sources, applicationEnvironment: environment()))
        } catch {
            return .failure(error)
        }
    }

    /// Шаг 5: файлы открываются и проверяются заново; `true`, если
    /// идентичность и контрольная сумма каждого прежние. Файл, который больше
    /// не проходит проверки, считается изменившимся: причину назовёт новый снимок.
    public func isUnchanged(_ snapshot: ConfigSnapshot) -> Bool {
        snapshot.sources.allSatisfy { source in
            guard case .success(let content) = reader.read(path: source.path) else { return false }
            return ConfigSource(content) == source
        }
    }

    /// Шаги 1 — 5: снимок, проверки вызывающей стороны, сверка файлов. При
    /// расхождении всё повторяется с новым снимком, не более трёх раз: новый
    /// снимок проходит и разбор, и проверки вызывающей стороны.
    public func run(configPath: String, checks: (ConfigSnapshot) -> Bool) -> Outcome {
        for _ in 0..<Self.attempts {
            switch snapshot(configPath: configPath) {
            case .failure(let refusal):
                return .refused(refusal)
            case .success(let snapshot):
                guard checks(snapshot) else { return .stopped }
                if isUnchanged(snapshot) { return .ready(snapshot) }
            }
        }
        return .refused(ConfigRefusal(.changedAfterCheckRepeatedly, file: configPath))
    }

    private func content(of path: String) throws(ConfigRefusal) -> ConfigFileContent {
        switch reader.read(path: path) {
        case .success(let content): return content
        case .failure(let failure): throw ConfigRefusal(failure, file: path)
        }
    }
}
