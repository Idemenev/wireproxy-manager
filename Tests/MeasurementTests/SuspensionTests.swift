import Foundation
import Testing
import TestSupport
import WireproxyCore
import WireproxySystem
import wpm_measure

/// Приостановка процесса для замеров (P1.1; quickstart.md, R-12, R-08):
/// `wpm-measure suspend`. Сигналы получает только экземпляр, принадлежность
/// которого подтверждена записью экземпляра и audit token. Испытания идут на
/// изолированной заглушке — собственном процессе `sleep` теста с маркером
/// экземпляра в окружении; запись лежит во временном каталоге. Настоящие
/// Manager и wireproxy не затрагиваются.
@Suite(.serialized) struct SuspensionTests {
    /// Процесс-заглушка с маркером экземпляра в окружении: `FakeWireproxy`
    /// с теми же аргументами, что у управляемого wireproxy. Окружение
    /// системных программ ядро не отдаёт, поэтому заглушка — своя программа.
    final class Stub {
        let installation: FakeWireproxyInstallation
        let process: Process
        let marker: String
        /// Audit token, зафиксированный сразу после запуска: сигналы — только по нему.
        let token: ProcessToken

        init(marker: String = UUID().uuidString, arguments: [String] = ["-c", "/dev/stdin"]) throws {
            self.marker = marker
            installation = try FakeWireproxyInstallation()
            // Срок жизни с запасом: если сигнал по токену не отправлен, заглушка завершится сама.
            try installation.writeControl(#"{"run": {"exitAfterMilliseconds": 60000}}"#)
            process = try installation.launch(arguments: arguments, environment: [OwnershipVerifier.markerVariable: marker])
            token = try TestProcessSignals.system.token(process.processIdentifier)
        }

        deinit {
            // Заглушка — собственный процесс теста: она завершается по токену запуска.
            SuspensionTests.deliver(SIGCONT, to: token)
            TestProcessSignals.system.terminate(token)
        }

        var pid: Int32 { process.processIdentifier }

        /// Приостановлена ли заглушка: состояние `SSTOP` по сведениям ядра.
        var isStopped: Bool {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
            return info.pbi_status == UInt32(SSTOP)
        }

        /// Ждёт состояния; не дольше `seconds`.
        func becomes(stopped: Bool, within seconds: Double) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if isStopped == stopped { return true }
                usleep(5000)
            }
            return isStopped == stopped
        }

        /// Остаётся ли в состоянии всё время `seconds`.
        func stays(stopped: Bool, for seconds: Double) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if isStopped != stopped { return false }
                usleep(5000)
            }
            return isStopped == stopped
        }
    }

    /// Каталог приложения с записью экземпляра заглушки.
    final class Stand {
        let temporary: TemporaryDirectory
        let directory: AppDirectory
        let stub: Stub

        init(stub: Stub? = nil) throws {
            temporary = try TemporaryDirectory(prefix: "wpm-suspend")
            directory = AppDirectory(url: temporary.url.appendingPathComponent("app", isDirectory: true))
            try directory.prepare()
            self.stub = try stub ?? Stub()
            try save(try Self.record(of: self.stub))
        }

        static func record(of stub: Stub, pid: Int32? = nil) throws -> InstanceRecord {
            let inspector = SystemProcessInspector()
            let target = pid ?? stub.pid
            guard case .success(let token) = inspector.token(forPID: target), case .success(let traits) = inspector.traits(forPID: target),
                let session = inspector.bootSessionUUID()
            else { throw StandFailure() }
            return InstanceRecord.launching(
                bootSessionUUID: session, launchMarker: stub.marker, executablePath: traits.executablePath, listeners: [],
                proxies: [.init(kind: .http, host: "127.0.0.1", port: 18088, usernameVariable: nil, passwordVariable: nil)]
            ).running(pid: target, pidVersion: token.pidVersion, processStartTime: traits.startTime)
        }

        func save(_ record: InstanceRecord) throws {
            try InstanceRecordFileStore(directory: directory).save(record)
        }

        var recordURL: URL { directory.instanceRecordURL }
    }

    struct StandFailure: Error {}

    /// Подкоманда либо оболочка над ней: строки ввода и вывода по одной.
    final class Driven {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        private var text = ""

        init(_ executable: String, _ arguments: [String]) throws {
            // Запись в канал завершившегося процесса — ошибка записи, а не завершение тестов.
            signal(SIGPIPE, SIG_IGN)
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = ["PATH": "/usr/bin:/bin"]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            token = try? TestProcessSignals.system.token(process.processIdentifier)
        }

        /// Audit token, зафиксированный сразу после запуска; `nil` — процесс уже
        /// завершился. После `exec` тест фиксирует токен заново.
        var token: ProcessToken?

        deinit {
            if let token { TestProcessSignals.system.terminate(token) }
        }

        /// Токен процесса; без него тест не засчитывается.
        func requireToken() throws -> ProcessToken {
            guard let token else { throw TestProcessSignals.MissingToken(pid: pid) }
            return token
        }

        var pid: Int32 { process.processIdentifier }

        func send(_ line: String) {
            try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        }

        func closeInput() {
            try? input.fileHandleForWriting.close()
        }

        /// Вывод, полученный к этому моменту.
        var lines: [String] {
            drain(waitingMilliseconds: 0)
            return text.split(separator: "\n").map(String.init)
        }

        /// Первая строка вывода с этим началом; ждёт её не дольше `seconds`.
        func line(_ prefix: String, within seconds: Double = 5) -> String? {
            let deadline = Date().addingTimeInterval(seconds)
            repeat {
                if let found = text.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }) { return String(found) }
                drain(waitingMilliseconds: 20)
            } while Date() < deadline
            return text.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }).map(String.init)
        }

        /// Значение строки `name=…`.
        func value(_ name: String, within seconds: Double = 5) -> String? {
            line(name + "=", within: seconds).map { String($0.dropFirst(name.count + 1)) }
        }

        /// Ждёт завершения; возвращает код либо `nil`.
        func exitCode(within seconds: Double = 5) -> Int32? {
            let deadline = Date().addingTimeInterval(seconds)
            while process.isRunning, Date() < deadline {
                drain(waitingMilliseconds: 20)
            }
            drain(waitingMilliseconds: 0)
            return process.isRunning ? nil : process.terminationStatus
        }

        private func drain(waitingMilliseconds: Int32) {
            let descriptor = output.fileHandleForReading.fileDescriptor
            var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            var buffer = [UInt8](repeating: 0, count: 4096)
            var wait = waitingMilliseconds
            while poll(&poller, 1, wait) > 0, poller.revents & Int16(POLLIN | POLLHUP) != 0 {
                let count = read(descriptor, &buffer, buffer.count)
                guard count > 0 else { return }
                text += String(decoding: buffer[0..<count], as: UTF8.self)
                wait = 0
            }
        }
    }

    static func measure() throws -> String {
        try FakeWireproxyInstallation.builtProductURL(named: "wpm-measure").path
    }

    static func suspend(_ stand: Stand, _ arguments: [String] = ["--max", "20"]) throws -> Driven {
        try Driven(try measure(), ["suspend", "--app-directory", stand.directory.url.path] + arguments)
    }

    /// Сигнал участнику испытания — по audit token (`ProcessWatch.send`, тот же
    /// вызов ядра, что у замеров); сигнала по PID нет.
    @discardableResult
    static func deliver(_ signal: Int32, to token: ProcessToken) -> ProcessWatch.Delivery {
        ProcessWatch.send(signal, to: token)
    }

    /// Токен сторожа по PID из вывода посредника: сторож жив и ждёт, его токен
    /// фиксируется сразу. Без токена тест не засчитывается.
    static func keeperToken(_ driven: Driven) throws -> ProcessToken {
        let pid = try #require(driven.value("keeper_pid").flatMap { Int32($0) })
        return try TestProcessSignals.system.token(pid)
    }

    /// Отпускает сторожа, остановленного в тестовой точке: сторож ждёт `SIGUSR1`.
    static func release(_ keeper: ProcessToken) {
        deliver(SIGUSR1, to: keeper)
    }

    // MARK: - Подтверждённый экземпляр

    @Test func theRecordedInstanceIsSuspendedAndResumedWithConfirmation() throws {
        let stand = try Stand()
        let measurer = try Self.suspend(stand)
        #expect(measurer.line("ready") != nil, "\(measurer.lines)")

        measurer.send("stop")
        #expect(measurer.value("suspended_at_ns") != nil)
        #expect(stand.stub.isStopped)
        measurer.send("resume")

        #expect(measurer.value("resumed") == "confirmed")
        #expect(measurer.value("resumed_by") == "command")
        #expect(!stand.stub.isStopped)
        #expect(measurer.exitCode() == 0)
    }

    @Test func aProcessWithTheSameArgumentsThatIsNotInTheRecordIsNeverSuspended() throws {
        let stand = try Stand()
        // Посторонний процесс: та же программа, те же аргументы, своё окружение.
        let foreign = try Stub()
        let measurer = try Self.suspend(stand)
        #expect(measurer.line("ready") != nil)
        measurer.send("stop")
        #expect(measurer.value("suspended_at_ns") != nil)

        #expect(foreign.stays(stopped: false, for: 0.3))
        measurer.send("resume")
        #expect(measurer.value("resumed") == "confirmed")
        #expect(!foreign.isStopped)
    }

    @Test func aRecordThatNamesAnotherProcessIsRefusedWithoutSignals() throws {
        let stand = try Stand()
        // Запись указывает на посторонний процесс, а маркер — заглушки: принадлежность не подтверждается.
        let foreign = try Stub()
        try stand.save(try Stand.record(of: stand.stub, pid: foreign.pid))

        let measurer = try Self.suspend(stand, ["--max", "20", "--now"])

        #expect(measurer.exitCode() == 2)
        #expect(measurer.value("result", within: 0) == "not_owned")
        #expect(foreign.stays(stopped: false, for: 0.3))
        #expect(!stand.stub.isStopped)
    }

    @Test(arguments: ["pid_version", "start_time"])
    func aRecordOfAReplacedInstanceIsRefused(field: String) throws {
        let stand = try Stand()
        var record = try Stand.record(of: stand.stub)
        // Экземпляр, на месте которого теперь другой: иная версия PID либо иное время старта.
        if field == "pid_version" {
            record.pidVersion = (record.pidVersion ?? 0) + 1
        } else {
            record.processStartTime = record.processStartTime.map { ProcessStartTime(seconds: $0.seconds - 1, microseconds: $0.microseconds) }
        }
        try stand.save(record)

        let measurer = try Self.suspend(stand, ["--max", "20", "--now"])

        #expect(measurer.exitCode() == 2)
        #expect(measurer.value("result", within: 0) == "not_owned")
        #expect(stand.stub.stays(stopped: false, for: 0.3))
    }

    /// Аргументы прежней подкоманды сторожа для заглушки стенда.
    static func keeperArguments(_ stand: Stand) throws -> [String] {
        guard case .success(let token) = SystemProcessInspector().token(forPID: stand.stub.pid) else { throw StandFailure() }
        return [
            "keeper", "--app-directory", stand.directory.url.path, "--pid", "\(token.pid)", "--token",
            token.words.map(String.init).joined(separator: ","), "--max", "20",
        ]
    }

    /// Сторож, запущенный без посредника.
    static func keeper(_ stand: Stand) throws -> Driven {
        try Driven(try Self.measure(), try Self.keeperArguments(stand))
    }

    @Test func aKeeperStartedDirectlyChecksTheRecordItself() throws {
        // Запись указывает на посторонний процесс: сторож сам проверяет принадлежность.
        let stand = try Stand()
        let foreign = try Stub()
        let arguments = try Self.keeperArguments(stand)
        try stand.save(try Stand.record(of: stand.stub, pid: foreign.pid))
        let keeper = try Driven(try Self.measure(), arguments)
        keeper.send("stop")

        #expect(keeper.exitCode() == 2)
        #expect(keeper.value("result", within: 0) == "refused")
        #expect(stand.stub.stays(stopped: false, for: 0.3))
        #expect(foreign.stays(stopped: false, for: 0.1))
    }

    @Test func aKeeperStartedDirectlyDoesNotTouchAProcessSuspendedBeforeTheMeasurement() throws {
        let stand = try Stand()
        #expect(Self.deliver(SIGSTOP, to: stand.stub.token) == .delivered)
        #expect(stand.stub.becomes(stopped: true, within: 1))
        let keeper = try Self.keeper(stand)
        keeper.send("stop")
        keeper.send("resume")

        #expect(keeper.exitCode() == 2)
        #expect(keeper.value("result", within: 0) == "already_stopped")
        #expect(stand.stub.stays(stopped: true, for: 0.3))
    }

    @Test func aKeeperStartedDirectlyDuringAMeasurementIsRefused() throws {
        // Идёт замер: блокировку каталога держит его сторож.
        let stand = try Stand()
        let measurer = try Self.suspend(stand)
        #expect(measurer.line("ready") != nil)
        let keeper = try Self.keeper(stand)

        #expect(keeper.exitCode() == 2)
        #expect(keeper.value("result", within: 0) == "busy")
        measurer.send("stop")
        #expect(measurer.value("suspended_at_ns") != nil)
        measurer.send("resume")
        #expect(measurer.value("resumed") == "confirmed")
    }

    @Test func aKeeperStartedDirectlyHoldsTheLockItself() throws {
        // Без посредника сторож — тот же замер со всеми проверками: блокировку он берёт сам.
        let stand = try Stand()
        let keeper = try Self.keeper(stand)
        #expect(keeper.line("armed") != nil)

        let measurer = try Self.suspend(stand, ["--max", "20", "--now"])
        #expect(measurer.exitCode() == 2)
        #expect(measurer.value("result", within: 0) == "busy")
        keeper.closeInput()
        #expect(keeper.exitCode() == 0)
    }

    @Test(arguments: ["1e30", "inf", "nan", "-1", "0"])
    func anInvalidLimitIsRefusedBeforeAnySignal(limit: String) throws {
        let stand = try Stand()
        var arguments = try Self.keeperArguments(stand)
        arguments[arguments.count - 1] = limit
        let keeper = try Driven(try Self.measure(), arguments)
        keeper.send("stop")
        let measurer = try Self.suspend(stand, ["--max", limit, "--now"])

        #expect(keeper.exitCode() == 64)
        #expect(measurer.exitCode() == 64)
        #expect(stand.stub.stays(stopped: false, for: 0.3))
    }

    @Test func aKeeperChecksTheStateAgainOnceItHasTheLock() throws {
        // Пока сторож ждёт блокировку, другой замер приостанавливает процесс и
        // гибнет целиком: процесс приостановлен уже до замера этого сторожа.
        let stand = try Stand()
        let first = try Self.suspend(stand, ["--max", "20", "--keeper-pause-at", "stop-announced"])
        #expect(first.line("ready") != nil)
        let firstKeeper = try Self.keeperToken(first)
        first.send("stop")
        #expect(first.line("point=stop-announced") != nil)
        let second = try Self.keeper(stand)
        usleep(200_000)
        Self.release(firstKeeper)
        #expect(first.value("suspended_at_ns") != nil)
        #expect(Self.deliver(SIGKILL, to: firstKeeper) == .delivered)
        #expect(Self.deliver(SIGKILL, to: try first.requireToken()) == .delivered)
        #expect(stand.stub.isStopped)

        #expect(second.exitCode(within: 5) == 2, "\(second.lines)")
        #expect(second.value("result", within: 0) == "already_stopped")
        #expect(stand.stub.stays(stopped: true, for: 0.3))
        let recovery = try Self.suspend(stand, ["--recover"])
        #expect(recovery.value("recovered") == "confirmed")
    }

    @Test func theFallbackResumptionRunsUnderTheLockOfTheMeasurement() throws {
        // Сторож погиб после сообщения о приостановке; пока посредник готовит резервное
        // возобновление, второй замер начаться не может: иначе `SIGCONT` снял бы его приостановку.
        let stand = try Stand()
        let first = try Self.suspend(
            stand, ["--max", "20", "--keeper-pause-at", "stop-announced", "--measurer-pause-at", "recovery"])
        #expect(first.line("ready") != nil)
        let firstKeeper = try Self.keeperToken(first)
        first.send("stop")
        #expect(first.line("point=stop-announced") != nil)
        #expect(Self.deliver(SIGKILL, to: firstKeeper) == .delivered)
        #expect(first.line("point=recovery") != nil)

        let second = try Self.suspend(stand, ["--max", "20", "--now"])
        #expect(second.exitCode() == 2, "\(second.lines)")
        #expect(second.value("result", within: 0) == "busy")

        Self.release(try first.requireToken())
        #expect(first.value("recovered") == "confirmed")
        #expect(stand.stub.stays(stopped: false, for: 0.3))
    }

    @Test func aParentThatTookBothLocksBeforeExecCannotStartAKeeper() throws {
        // Родитель берёт блокировку каталога и блокировку записи на чтение файла записи,
        // порождает «сторожа» и выполняет `exec` в другую подкоманду той же утилиты.
        // Блокировки переживают `exec`, но сторож берёт блокировку каталога сам, на
        // своём описании: занятую — не получает.
        let stand = try Stand()
        let script = """
            BEGIN { $^F = 10 } use Fcntl qw(:flock F_SETLK F_RDLCK SEEK_SET O_RDONLY); use POSIX;
            my ($dir, $tool, @keeper) = @ARGV;
            open(my $d, '<', $dir) or die; POSIX::dup2(fileno($d), 3); open(my $l, '<&=3') or die;
            flock($l, LOCK_EX | LOCK_NB) or die "lock";
            open(my $r, '<', "$dir/instance.json") or die;
            my $lk = pack('q q l s s', 0, 0, 0, F_RDLCK, SEEK_SET);
            fcntl($r, F_SETLK, $lk) or die "record lock";
            my $child = fork();
            if ($child == 0) { select(undef, undef, undef, 0.5); exec $tool, @keeper; }
            exec $tool, 'sample', '--pid', $$, '--duration', '5';
            """
        let both = try Driven("/usr/bin/perl", ["-e", script, stand.directory.url.path, try Self.measure()] + (try Self.keeperArguments(stand)))
        // «Сторож» запускается через 0,5 с после `exec` родителя в `sample`.
        usleep(1_300_000)
        both.send("stop")

        // Сторож ждёт освобождения блокировки до 2 секунд и отвечает `busy`.
        #expect(both.value("result", within: 4) == "busy", "\(both.lines)")
        #expect(!both.lines.contains("armed"), "\(both.lines)")
        #expect(stand.stub.stays(stopped: false, for: 0.5))
    }

    // MARK: - Права доступа и сама запись

    @Test(arguments: ["directory_mode", "record_mode", "record_link", "record_hard_link", "directory_acl", "record_acl"])
    func aRecordThatIsNotProtectedIsRefused(defect: String) throws {
        let stand = try Stand()
        let record = stand.recordURL.path
        switch defect {
        case "directory_mode": chmod(stand.directory.url.path, 0o755)
        case "record_mode": chmod(record, 0o644)
        case "record_link":
            let moved = stand.temporary.url.appendingPathComponent("elsewhere.json").path
            rename(record, moved)
            symlink(moved, record)
        case "record_hard_link": link(record, stand.temporary.url.appendingPathComponent("second.json").path)
        case "directory_acl": _ = try NetworkScriptsTests.run("/bin/chmod", ["+a", "everyone allow list", stand.directory.url.path])
        default: _ = try NetworkScriptsTests.run("/bin/chmod", ["+a", "everyone allow read", record])
        }

        let measurer = try Self.suspend(stand, ["--max", "20", "--now"])

        #expect(measurer.exitCode() == 2)
        #expect(measurer.value("result", within: 0) == "refused")
        #expect(stand.stub.stays(stopped: false, for: 0.2))
    }

    // MARK: - Чужая приостановка и второй измеритель

    @Test func aProcessSuspendedBeforeTheMeasurementIsNeitherSuspendedNorResumed() throws {
        let stand = try Stand()
        #expect(Self.deliver(SIGSTOP, to: stand.stub.token) == .delivered)
        #expect(stand.stub.becomes(stopped: true, within: 1))

        let measurer = try Self.suspend(stand, ["--max", "20", "--now"])

        #expect(measurer.exitCode() == 2)
        #expect(measurer.value("result", within: 0) == "already_stopped")
        // Приостановку, сделанную до замера, измеритель не снимает.
        #expect(stand.stub.stays(stopped: true, for: 0.3))
    }

    @Test func aSecondMeasurerAndRecoveryAreRefusedWhileTheFirstIsActive() throws {
        let stand = try Stand()
        let first = try Self.suspend(stand)
        #expect(first.line("ready") != nil)
        first.send("stop")
        #expect(first.value("suspended_at_ns") != nil)

        let second = try Self.suspend(stand, ["--max", "20", "--now"])
        let recovery = try Self.suspend(stand, ["--recover"])

        #expect(second.exitCode() == 2)
        #expect(second.value("result", within: 0) == "busy")
        #expect(recovery.exitCode() == 2)
        #expect(recovery.value("result", within: 0) == "busy")
        #expect(stand.stub.isStopped)
        first.send("resume")
        #expect(first.value("resumed") == "confirmed")
    }

    // MARK: - Срок

    @Test func theLimitIsCountedFromTheActualSuspensionNotFromTheStart() throws {
        let stand = try Stand()
        let measurer = try Self.suspend(stand, ["--max", "1.5"])
        #expect(measurer.line("ready") != nil)
        // Сторож уже работает, а приостановки ещё нет.
        usleep(2_000_000)
        measurer.send("stop")
        #expect(measurer.value("suspended_at_ns") != nil)

        // Через секунду после приостановки процесс всё ещё приостановлен: срок не шёл до неё.
        #expect(stand.stub.stays(stopped: true, for: 1))
        #expect(stand.stub.becomes(stopped: false, within: 1.5))
        #expect(measurer.value("resumed_by") == "deadline")
        #expect(measurer.value("resumed") == "confirmed")
    }

    @Test func aProcessThatEndsDuringTheSuspensionIsReportedAndNothingElseIsSignalled() throws {
        let stand = try Stand()
        let measurer = try Self.suspend(stand)
        #expect(measurer.line("ready") != nil)
        measurer.send("stop")
        #expect(measurer.value("suspended_at_ns") != nil)

        #expect(Self.deliver(SIGKILL, to: stand.stub.token) == .delivered)
        stand.stub.process.waitUntilExit()
        measurer.send("resume")

        #expect(measurer.value("result") == "gone")
        #expect(measurer.exitCode() == 3)
    }

    // MARK: - Аварийное завершение участников

    /// Кого завершают `SIGKILL` в точке протокола.
    enum Victim: String, CaseIterable, Sendable {
        case measurer, keeper, parent, group
    }

    static let points = ["stop-announced", "stop-sent", "stopped"]

    static let crashes: [(Victim, String)] = Victim.allCases.flatMap { victim in points.map { (victim, $0) } }

    @Test(arguments: crashes)
    func aCrashAtAnyPointOfTheProtocolEndsWithTheProcessResumed(victim: Victim, point: String) throws {
        let stand = try Stand()
        // Измеритель запущен оболочкой — лидером своей группы процессов, как скрипт замера в терминале.
        let parent = try Driven(
            "/usr/bin/perl",
            [
                "-e", "setpgrp(0, 0); exec @ARGV", "/bin/sh", "-c", #""$0" suspend --app-directory "$1" --max 20 --keeper-pause-at "$2"; exit 0"#,
                try Self.measure(), stand.directory.url.path, point,
            ])
        #expect(parent.line("ready") != nil)
        let keeper = try Self.keeperToken(parent)
        defer { Self.release(keeper) }
        let measurer = try TestProcessSignals.system.token(try #require(Self.child(of: parent.pid)))
        // Оболочка — уже после `exec` из perl: её токен фиксируется сейчас; она
        // ждёт измерителя и жива.
        parent.token = try TestProcessSignals.system.token(parent.pid)
        let leader = try parent.requireToken()
        parent.send("stop")
        #expect(parent.line("point=\(point)") != nil)

        switch victim {
        case .measurer: #expect(Self.deliver(SIGKILL, to: measurer) == .delivered)
        case .keeper: #expect(Self.deliver(SIGKILL, to: keeper) == .delivered)
        case .parent: #expect(Self.deliver(SIGKILL, to: leader) == .delivered)
        case .group:
            // Сигнал группе адресуется по её номеру — это и есть испытание. Лидер
            // группы — оболочка теста — подтверждён токеном непосредственно перед
            // сигналом: пока он жив, номер группы не может достаться другой группе.
            try #require(ProcessWatch.state(of: leader) != .gone)
            #expect(killpg(leader.pid, SIGKILL) == 0)
        }
        // Сторож, если жив, продолжает с точки остановки.
        Self.release(keeper)

        // Итог — когда сторож завершился: процесс возобновлён и больше не приостанавливается.
        #expect(TestProcessSignals.system.awaitGone(keeper, timeout: 5))
        #expect(stand.stub.becomes(stopped: false, within: 3))
        #expect(stand.stub.stays(stopped: false, for: 0.5))
    }

    @Test func whenBothTheMeasurerAndTheKeeperAreKilledRecoveryResumesTheProcess() throws {
        let stand = try Stand()
        let measurer = try Self.suspend(stand, ["--max", "20", "--keeper-pause-at", "stopped"])
        #expect(measurer.line("ready") != nil)
        let keeper = try Self.keeperToken(measurer)
        measurer.send("stop")
        #expect(measurer.line("point=stopped") != nil)

        #expect(Self.deliver(SIGKILL, to: keeper) == .delivered)
        #expect(Self.deliver(SIGKILL, to: try measurer.requireToken()) == .delivered)
        // Остаток, принятый пользователем: процесс остаётся приостановленным.
        #expect(stand.stub.stays(stopped: true, for: 0.5))

        let recovery = try Self.suspend(stand, ["--recover"])
        #expect(recovery.value("recovered") == "confirmed")
        #expect(recovery.exitCode() == 0)
        #expect(stand.stub.stays(stopped: false, for: 0.3))
    }

    /// Команда восстановления так, как её выполнит человек: скопированная
    /// строка, обычный `PATH`, другая рабочая папка.
    static func runPrinted(_ command: String) throws -> NetworkScriptsTests.Outcome {
        let elsewhere = try TemporaryDirectory(prefix: "wpm-elsewhere")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", command]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.currentDirectoryURL = elsewhere.url
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return withExtendedLifetime(elsewhere) { NetworkScriptsTests.Outcome(exitCode: process.terminationStatus, output: output) }
    }

    /// Посредник не дождался блокировки каталога после гибели сторожа и
    /// напечатал команду восстановления: она запускается как напечатана и
    /// возобновляет именно этот экземпляр.
    @Test func theRecoveryCommandPrintedByTheMeasurerRunsAsPrinted() throws {
        let stand = try Stand()
        let measurer = try Self.suspend(stand, ["--max", "20", "--keeper-pause-at", "stopped", "--recovery-wait-ms", "300"])
        #expect(measurer.line("ready") != nil)
        let keeper = try Self.keeperToken(measurer)
        measurer.send("stop")
        #expect(measurer.line("point=stopped") != nil)
        // Посредник стоит, пока сторож гибнет и блокировку берёт тест: он увидит её занятой.
        let measurerToken = try measurer.requireToken()
        #expect(Self.deliver(SIGSTOP, to: measurerToken) == .delivered)
        #expect(Self.deliver(SIGKILL, to: keeper) == .delivered)
        let lock = open(stand.directory.url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        defer { close(lock) }
        var locked = false
        for _ in 0..<200 where !locked {
            locked = flock(lock, LOCK_EX | LOCK_NB) == 0
            if !locked { usleep(10_000) }
        }
        try #require(locked)
        #expect(Self.deliver(SIGCONT, to: measurerToken) == .delivered)
        let reason = try #require(measurer.value("reason"))
        #expect(measurer.exitCode() == 3)
        flock(lock, LOCK_UN)
        #expect(stand.stub.isStopped)

        let command = try #require(reason.components(separatedBy: "; run: ").last)
        let outcome = try Self.runPrinted(command)
        #expect(outcome.exitCode == 0, "\(command)\n\(outcome.output)")
        #expect(outcome.output.contains("recovered=confirmed"))
        #expect(stand.stub.becomes(stopped: false, within: 2))
    }

    /// Предупреждение скриптов замера срока о неподтверждённом возобновлении:
    /// напечатанная команда запускается как напечатана — с утилитой, которой
    /// пользовался скрипт, даже если её путь был задан относительно.
    @Test(arguments: [ManualResultScriptTests.manual, ManualResultScriptTests.automatic])
    func theRecoveryCommandPrintedByAScriptRunsAsPrinted(script: String) throws {
        let stand = try Stand()
        #expect(Self.deliver(SIGSTOP, to: stand.stub.token) == .delivered)
        #expect(stand.stub.becomes(stopped: true, within: 2))
        let tool = try FakeWireproxyInstallation.builtProductURL(named: "wpm-measure")
        let outcome = try ManualResultScriptTests.evaluate(
            script, ["suspension.txt#resumed=confirmed": "resumed=unconfirmed"],
            environment: ["WPM_APP_DIRECTORY": stand.directory.url.path, "WPM_MEASURE": "./wpm-measure"],
            workingDirectory: tool.deletingLastPathComponent().path)
        let warning = try #require(outcome.output.split(separator: "\n").first { $0.hasPrefix("WARNING") })
        let command = try #require(warning.components(separatedBy: "; run: ").last)

        let recovery = try Self.runPrinted(command)
        #expect(recovery.exitCode == 0, "\(command)\n\(recovery.output)")
        #expect(recovery.output.contains("recovered=confirmed"))
        #expect(stand.stub.becomes(stopped: false, within: 2))
    }

    @Test func recoveryOfAProcessThatIsNotSuspendedDoesNothing() throws {
        let stand = try Stand()
        let recovery = try Self.suspend(stand, ["--recover"])
        #expect(recovery.value("result") == "not_suspended")
        #expect(recovery.exitCode() == 0)
    }

    @Test func theLockIsHeldByTheKeeperAfterTheMeasurerIsKilled() throws {
        let stand = try Stand()
        let measurer = try Self.suspend(stand, ["--max", "20", "--keeper-pause-at", "stopped"])
        #expect(measurer.line("ready") != nil)
        let keeper = try Self.keeperToken(measurer)
        defer { Self.release(keeper) }
        measurer.send("stop")
        #expect(measurer.line("point=stopped") != nil)
        #expect(Self.deliver(SIGKILL, to: try measurer.requireToken()) == .delivered)

        // Блокировка унаследована сторожем: второй измеритель не начинает.
        let second = try Self.suspend(stand, ["--max", "20", "--now"])
        #expect(second.exitCode() == 2)
        #expect(second.value("result", within: 0) == "busy")

        // Сторож продолжает, видит конец канала, возобновляет процесс и выходит — блокировка снята.
        Self.release(keeper)
        #expect(stand.stub.becomes(stopped: false, within: 3))
        var third: Driven?
        let deadline = Date().addingTimeInterval(3)
        repeat {
            third = try Self.suspend(stand)
            if third?.line("ready", within: 1) != nil { break }
        } while Date() < deadline
        #expect(third?.line("ready", within: 0) != nil)
        third?.closeInput()
        #expect(third?.exitCode() == 0)
    }

    /// Дочерний процесс оболочки: сам измеритель.
    static func child(of parent: Int32) -> Int32? {
        let deadline = Date().addingTimeInterval(3)
        repeat {
            if let outcome = try? NetworkScriptsTests.run("/usr/bin/pgrep", ["-P", "\(parent)"]),
                let pid = outcome.output.split(separator: "\n").first.flatMap({ Int32($0) })
            {
                return pid
            }
            usleep(20_000)
        } while Date() < deadline
        return nil
    }

    // MARK: - Скрипты замеров: каналы к посреднику (bash 3.2)

    /// Оболочка с общими частями скриптов замеров и каталогом стенда.
    static func scripted(_ stand: Stand, _ body: String) throws -> Driven {
        let common = NetworkScriptsTests.root.appendingPathComponent("Scripts/measure-common.sh").path
        let prologue = """
            set -euo pipefail
            ROOT="$1"; WORK="$(mktemp -d)"; export WPM_APP_DIRECTORY="$2"; export WPM_MEASURE="$3"
            . "$4"
            measure_tool
            trap cleanup EXIT

            """
        return try Driven(
            "/bin/bash",
            ["-c", prologue + body, "bash", NetworkScriptsTests.root.path, stand.directory.url.path, try Self.measure(), common])
    }

    @Test func theScriptSuspendsAndResumesThroughTheMeasurer() throws {
        let stand = try Stand()
        let script = try Self.scripted(
            stand,
            """
            start_suspender 20
            expect_line ready 10 > /dev/null
            echo stop >&7
            echo "suspended=$(expect_line suspended_at_ns= 5)"
            echo "state=$(ps -o stat= -p "$(sed -n 's/^pid=//p' "$WORK/suspension.txt")")"
            finish_suspender
            grep -x 'resumed=confirmed' "$WORK/suspension.txt"
            """)

        #expect(script.value("suspended", within: 10) != nil)
        #expect(script.value("state")?.contains("T") == true)
        #expect(script.line("resumed=confirmed") != nil)
        #expect(script.exitCode() == 0)
        #expect(!stand.stub.isStopped)
    }

    @Test func killingTheScriptDuringTheSuspensionResumesTheProcess() throws {
        let stand = try Stand()
        let script = try Self.scripted(
            stand,
            """
            start_suspender 20
            expect_line ready 10 > /dev/null
            echo stop >&7
            echo "suspended=$(expect_line suspended_at_ns= 5)"
            sleep 30
            """)
        #expect(script.value("suspended", within: 10) != nil)
        #expect(stand.stub.isStopped)

        #expect(Self.deliver(SIGKILL, to: try script.requireToken()) == .delivered)

        #expect(stand.stub.becomes(stopped: false, within: 3))
        #expect(stand.stub.stays(stopped: false, for: 0.5))
    }
}
