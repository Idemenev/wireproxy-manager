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
