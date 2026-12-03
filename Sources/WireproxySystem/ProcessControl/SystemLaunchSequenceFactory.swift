import Foundation
import WireproxyCore

/// Сборка последовательности запуска из системных адаптеров.
///
/// Создаётся один раз на всё время работы приложения. Предварительная проверка
/// у всех последовательностей общая: процесс проверки остаётся под наблюдением
/// между командами Start, и пока его завершение не подтверждено, следующая
/// проверка не запускается (contracts/process-launch.md).
public struct SystemLaunchSequenceFactory: Sendable {
    private let recordStore: any InstanceRecordStore
    private let logStore: any LogStore
    private let preflight: SystemPreflightRunner

    public init(
        recordStore: any InstanceRecordStore, logStore: any LogStore, preflight: SystemPreflightRunner = SystemPreflightRunner()
    ) {
        self.recordStore = recordStore
        self.logStore = logStore
        self.preflight = preflight
    }

    /// Завершение процесса предварительной проверки ещё не подтверждено.
    public var isCheckPending: Bool { preflight.isBusy }

    /// Предварительная проверка этой сборки: по ней выход из приложения
    /// завершает идущий процесс проверки (FR-066).
    public var preflightRunner: any PreflightRunner { preflight }

    /// Последовательность одного запуска; маркер экземпляра задаёт вызывающая сторона.
    public func sequence(marker: String) -> LaunchSequence {
        LaunchSequence(
            preparation: ConfigPreparation(reader: SystemConfigFileReader()) { ProcessInfo.processInfo.environment },
            preflight: preflight, addressProbe: ListenAddressProbe(), recordStore: recordStore,
            launcher: FoundationProcessLauncher(), inspector: SystemProcessInspector(), logStore: logStore,
            clock: SystemClock(), currentUserID: getuid(), workingDirectory: NSHomeDirectory(),
            canonicalPath: { SystemProcessInspector.canonicalPath(of: $0) }, makeMarker: { marker },
            pause: { usleep(50_000) })
    }
}

/// Сборка супервизора из системных адаптеров: одна на всё время работы приложения.
public enum SystemSupervisor {
    /// Пауза между повторами проверки принадлежности при восстановлении (R-08).
    public static let recoveryPause: TimeInterval = 0.5

    public static func make(
        directory: AppDirectory, settings: any SettingsStore, logStore: any LogStore,
        preflight: SystemPreflightRunner = SystemPreflightRunner(),
        makeOutput: @escaping @Sendable () -> any OutputConsumer = { DiscardingOutputConsumer() },
        onChange: @escaping @Sendable (SupervisorStatus) -> Void = { _ in }
    ) -> Supervisor {
        let recordStore = InstanceRecordFileStore(directory: directory)
        let inspector = SystemProcessInspector()
        // Предварительная проверка общая для всех запусков и для выхода.
        let sequences = SystemLaunchSequenceFactory(recordStore: recordStore, logStore: logStore, preflight: preflight)
        return Supervisor(
            makeSequence: { sequences.sequence(marker: $0) }, settings: settings, sender: AuditTokenSignalSender(),
            inspector: inspector, preflight: sequences.preflightRunner, recordStore: recordStore, logStore: logStore,
            clock: SystemClock(),
            recovery: Recovery(
                recordStore: recordStore, inspector: inspector, exitWatcher: SystemProcessExitWatcher(),
                currentUserID: getuid(), pause: { Thread.sleep(forTimeInterval: recoveryPause) }),
            makeOutput: makeOutput, onChange: onChange)
    }
}

/// Хранилище, которое отбрасывает записи: для тестов без логов. Приложение с
/// историей 3 пользуется `SegmentedLogStore`.
public struct DiscardingLogStore: LogStore {
    public init() {}

    public func appendOutputLine(_ line: Data, receivedAt: Date) {}

    public func appendMessage(_ message: DiagnosticMessage, createdAt: Date) {}

    public func latestRecords(limit: Int) -> [StoredLogRecord] { [] }
}
