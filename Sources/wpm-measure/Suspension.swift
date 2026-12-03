import Darwin
import Foundation
import WireproxyCore
import WireproxySystem

/// Приостановка управляемого wireproxy на время замера (P1.1; quickstart.md,
/// R-12, R-08).
///
///   wpm-measure suspend [--app-directory <каталог>] --max <секунды> [--now]
///   wpm-measure suspend [--app-directory <каталог>] --recover
///
/// Экземпляр берётся из записи экземпляра Manager и подтверждается той же
/// проверкой принадлежности, что у приложения (`OwnershipVerifier`): сеанс
/// загрузки, audit token, пользователь, маркер, путь, время старта. Сигналы —
/// только по audit token.
///
/// Участвуют два процесса. Посредник (эта подкоманда) говорит со скриптом
/// строками на stdin и stdout и сам `SIGSTOP` не отправляет никогда. Сторож —
/// отдельный процесс в своём сеансе — единственный, кто отправляет и `SIGSTOP`,
/// и `SIGCONT`: сначала сообщает посреднику, что приостанавливает, затем
/// приостанавливает и возобновляет; после возобновления завершается.
///
/// Процесс возобновляется:
/// - по команде `resume`;
/// - когда посредник завершился любым образом: у сторожа закрывается канал;
/// - когда завершился скрипт: посредник видит конец stdin либо завершение родителя;
/// - по сигналам INT, TERM, HUP;
/// - по сроку `--max` от отправки `SIGSTOP`;
/// - если сторож погиб после сообщения о приостановке, `SIGCONT` отправляет посредник.
///
/// Блокировка каталога приложения исключает второй измеритель и `--recover`,
/// пока жив хоть один из двух процессов. Процесс, приостановленный до замера,
/// не трогается. Замер требует, чтобы никто другой не управлял приостановкой
/// этого процесса.
///
/// Команды stdin: `stop`, `resume`; с `--now` приостановка сразу, а любая строка
/// либо конец ввода — возобновление.
package enum Suspension {
    static let usage =
        "wpm-measure suspend [--app-directory <directory>] --max <seconds> [--now]\n       wpm-measure suspend [--app-directory <directory>] --recover"

    /// Сколько ждать подтверждения смены состояния процесса.
    static let confirmation: UInt64 = 1_000_000_000
    /// Наибольший срок приостановки, секунды.
    static let longestLimit = 3600.0
    /// Сколько посредник ждёт блокировки каталога перед резервным возобновлением.
    static let recoveryLockWait: UInt64 = 120_000_000_000

    /// Срок приостановки из аргумента: конечное число больше нуля и не больше часа.
    /// Проверяется до любого сигнала: перевод в наносекунды не должен сорваться после `SIGSTOP`.
    static func limit(_ text: String?) -> Double? {
        guard let value = text.flatMap(Double.init), value.isFinite, value > 0, value <= longestLimit else { return nil }
        return value
    }

    /// Команда восстановления экземпляра того же каталога приложения, готовая
    /// к запуску из любой рабочей папки с любым `PATH`: абсолютный путь к самой
    /// утилите и абсолютный каталог. Без каталога `--recover` взял бы каталог
    /// по умолчанию. Пути — в одинарных кавычках, одинарная кавычка внутри — `'\''`.
    package static func recoveryCommand(executable: String, directory: URL) -> String {
        func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return "\(quoted(URL(fileURLWithPath: executable).path)) suspend --app-directory \(quoted(directory.path)) --recover"
    }

    static func run(_ arguments: [String]) -> Int32? {
        let isRecovery = arguments.contains("--recover")
        let maximum = limit(value(of: "--max", in: arguments))
        guard isRecovery || maximum != nil else { return nil }
        let directory = value(of: "--app-directory", in: arguments).map { URL(fileURLWithPath: $0) } ?? AppDirectory.defaultURL()
        setlinebuf(stdout)
        signal(SIGPIPE, SIG_IGN)

        let opened: InstanceAccess.Opened
        switch InstanceAccess.open(directory) {
        case .success(let value): opened = value
        case .failure(let refusal):
            print("result=refused")
            print("reason=\(refusal.reason)")
            return 2
        }
        let check = OwnershipVerifier(inspector: SystemProcessInspector(), currentUserID: getuid()).check(opened.record)
        guard case .own(let owned) = check else {
            close(opened.directory)
            print("result=not_owned")
            switch check {
            case .unavailable: print("reason=the process cannot be examined now")
            case .ambiguous: print("reason=the process does not match the instance record unambiguously")
            default: print("reason=the instance record does not describe a process of this user that is running now")
            }
            return 2
        }
        // Блокировка: второй измеритель и восстановление ждут конца этого замера.
        guard flock(opened.directory, LOCK_EX | LOCK_NB) == 0 else {
            close(opened.directory)
            print("result=busy")
            print("reason=another measurement or recovery holds the application directory")
            return 2
        }
        let token = owned.token
        print("pid=\(token.pid)")
        print("pid_version=\(token.pidVersion)")

        if isRecovery { return recover(token) }
        switch ProcessWatch.state(of: token) {
        case .stopped:
            // Приостановлен до замера: не замеряется и не возобновляется.
            print("result=already_stopped")
            return 2
        case .gone:
            print("result=gone")
            return 2
        case .running:
            break
        }
        // swift-format-ignore: NeverForceUnwrap
        return Frontend(token: token, lock: opened.directory, directory: directory, maximum: maximum!, arguments: arguments).run()
    }

    /// `--recover`: возобновление процесса, приостановленного замером, который
    /// не довёл дело до конца, — только подтверждённого экземпляра и по токену.
    static func recover(_ token: ProcessToken) -> Int32 {
        switch ProcessWatch.state(of: token) {
        case .running:
            print("result=not_suspended")
            return 0
        case .gone:
            print("result=gone")
            return 3
        case .stopped:
            return resumeConfirmed(token, label: "recovered")
        }
    }

    /// Отправляет `SIGCONT` и ждёт фактического выхода из приостановки.
    static func resumeConfirmed(_ token: ProcessToken, label: String) -> Int32 {
        switch ProcessWatch.send(SIGCONT, to: token) {
        case .gone:
            print("result=gone")
            return 3
        case .failed(let code):
            print("\(label)=unconfirmed")
            print("reason=SIGCONT failed with errno \(code)")
            return 3
        case .delivered:
            break
        }
        let seen = ProcessWatch.awaitState(.running, of: token, timeout: confirmation)
        switch seen.state {
        case .running:
            print("\(label)_at_ns=\(seen.at)")
            print("\(label)=confirmed")
            return 0
        case .gone:
            print("result=gone")
            return 3
        case .stopped:
            print("\(label)=unconfirmed")
            return 3
        }
    }

    /// Посредник: строки скрипта — сторожу, строки сторожа — скрипту.
    final class Frontend {
        let token: ProcessToken
        let lock: Int32
        let directory: URL
        let maximum: Double
        let startsAtOnce: Bool
        let pausePoint: String?
        /// Тестовая точка самого посредника.
        let measurerPause: String?
        /// Сколько ждать блокировки перед резервным возобновлением; тестам — `--recovery-wait-ms`.
        let recoveryWait: UInt64
        let loop = EventLoop()
        var command: Int32 = -1
        var keeper: pid_t = 0
        var isAnnounced = false
        var isFinished = false

        init(token: ProcessToken, lock: Int32, directory: URL, maximum: Double, arguments: [String]) {
            self.token = token
            self.lock = lock
            self.directory = directory
            self.maximum = maximum
            startsAtOnce = arguments.contains("--now")
            pausePoint = value(of: "--keeper-pause-at", in: arguments)
            measurerPause = value(of: "--measurer-pause-at", in: arguments)
            recoveryWait = value(of: "--recovery-wait-ms", in: arguments).flatMap { UInt64($0) }.flatMap { $0 <= 120_000 ? $0 * 1_000_000 : nil }
                ?? recoveryLockWait
        }

        func run() -> Int32 {
            var toKeeper: [Int32] = [0, 0]
            var keeperOutput: [Int32] = [0, 0]
            guard pipe(&toKeeper) == 0, pipe(&keeperOutput) == 0 else {
                print("result=failed")
                return 3
            }
            for descriptor in [toKeeper[1], keeperOutput[0]] { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
            // Блокировку каталога сторож берёт сам, на своём описании: посредник
            // отпускает свою перед его запуском. Если её перехватит другой
            // измеритель, сторож ответит `busy` и ничего не приостановит.
            // Дескриптор остаётся: резервное возобновление снова берёт блокировку.
            flock(lock, LOCK_UN)
            guard let spawned = spawnKeeper(input: toKeeper[0], output: keeperOutput[1]) else {
                print("result=failed")
                print("reason=the keeper did not start")
                return 3
            }
            keeper = spawned
            close(toKeeper[0])
            close(keeperOutput[1])
            command = toKeeper[1]
            print("keeper_pid=\(keeper)")

            let script = LineReader(0)
            let keeperLines = LineReader(keeperOutput[0])
            loop.read(0)
            loop.read(keeperOutput[0])
            for number in [SIGINT, SIGTERM, SIGHUP, SIGUSR1] { loop.signal(number) }
            let parent = getppid()
            if parent <= 1 || !loop.exit(of: parent) { closeCommand() }

            while true {
                for event in loop.next() {
                    switch event {
                    case .readable(0):
                        for line in script.take() { fromScript(line) }
                        if script.isFinished {
                            loop.ignore(0)
                            closeCommand()
                        }
                    case .readable:
                        for line in keeperLines.take() { fromKeeper(line) }
                        if keeperLines.isFinished { return keeperEnded() }
                    case .signal(SIGUSR1):
                        break
                    case .exited, .signal:
                        // Скрипт завершился либо прерван: сторож возобновит процесс.
                        closeCommand()
                    case .timer:
                        break
                    }
                }
            }
        }

        func fromScript(_ line: String) {
            if startsAtOnce {
                closeCommand()
                return
            }
            switch line.trimmingCharacters(in: .whitespaces) {
            case "stop": send("stop")
            case "resume": send("resume")
            default: break
            }
        }

        func fromKeeper(_ line: String) {
            if line == "armed" {
                print("ready")
                if startsAtOnce {
                    FileHandle.standardError.write(Data("wireproxy is suspended; press Return to resume it\n".utf8))
                    send("stop")
                }
                return
            }
            if line == "stop_announced" { isAnnounced = true }
            if line.hasPrefix("resumed=") || line.hasPrefix("result=") { isFinished = true }
            print(line)
        }

        func send(_ line: String) {
            guard command >= 0 else { return }
            let data = Array((line + "\n").utf8)
            _ = data.withUnsafeBytes { write(command, $0.baseAddress, $0.count) }
        }

        func closeCommand() {
            guard command >= 0 else { return }
            close(command)
            command = -1
        }

        /// Сторож завершился. Если он объявил приостановку и не сообщил итог,
        /// `SIGCONT` отправляет посредник: отсутствие видимой приостановки ещё
        /// не значит, что отправленный `SIGSTOP` не подействует.
        func keeperEnded() -> Int32 {
            closeCommand()
            var status: Int32 = 0
            waitpid(keeper, &status, 0)
            let keeperCode = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            if isFinished { return keeperCode }
            print("keeper_lost=\(keeperCode)")
            guard isAnnounced else {
                print("result=not_suspended")
                return 3
            }
            // Резервное возобновление — под той же исключительной блокировкой, что
            // и замер: иначе `SIGCONT` мог бы снять приостановку другого замера,
            // начатого после гибели сторожа.
            let deadline = ProcessWatch.now() + recoveryWait
            while flock(lock, LOCK_EX | LOCK_NB) != 0 {
                guard ProcessWatch.now() < deadline else {
                    print("recovered=unconfirmed")
                    print("reason=the application directory stayed locked; run: \(Suspension.recoveryCommand(executable: Bundle.main.executablePath ?? CommandLine.arguments[0], directory: directory))")
                    return 3
                }
                usleep(50_000)
            }
            pause("recovery")
            _ = resumeConfirmed(token, label: "recovered")
            return 3
        }

        /// Тестовая точка посредника: сообщает о ней и ждёт `SIGUSR1`.
        func pause(_ point: String) {
            guard point == measurerPause else { return }
            print("point=\(point)")
            while !loop.next().contains(.signal(SIGUSR1)) {}
        }

        /// Запускает сторожа — ту же утилиту отдельным процессом в своём сеансе.
        func spawnKeeper(input: Int32, output: Int32) -> pid_t? {
            guard let executable = Bundle.main.executablePath else { return nil }
            var arguments = [
                executable, "keeper", "--app-directory", directory.path, "--pid", "\(token.pid)", "--token",
                token.words.map(String.init).joined(separator: ","), "--max", "\(maximum)",
            ]
            if let pausePoint { arguments += ["--pause-at", pausePoint] }
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            // Каналы — на 0 и 1, stderr — свой; остальные дескрипторы не наследуются.
            posix_spawn_file_actions_adddup2(&actions, input, 0)
            posix_spawn_file_actions_adddup2(&actions, output, 1)
            posix_spawn_file_actions_addinherit_np(&actions, 2)
            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            // Свой сеанс: завершение группы процессов скрипта сторожа не задевает.
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
            var defaults = sigset_t()
            sigfillset(&defaults)
            posix_spawnattr_setsigdefault(&attributes, &defaults)
            var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
            defer { for pointer in argv { free(pointer) } }
            var pid: pid_t = 0
            guard posix_spawn(&pid, executable, &actions, &attributes, &argv, environ) == 0 else { return nil }
            return pid
        }
    }
}

/// Сторож приостановки: единственный процесс, который отправляет `SIGSTOP` и
/// `SIGCONT`. Состояния: ждёт → приостановил → завершён; из «завершён» назад
/// пути нет, поэтому запоздалого `SIGSTOP` после возобновления не бывает.
///
///   wpm-measure keeper --app-directory <каталог> --pid <PID> --token <8 слов> --max <секунды> [--pause-at <точка>]
///
/// Обычно его запускает посредник; канал команд — stdin, сообщения — stdout.
/// От происхождения сторож не зависит: все проверки он выполняет сам — запись
/// экземпляра и права, принадлежность, совпадение токена, «не приостановлен
/// до замера», — и сам берёт исключительную блокировку каталога на своём
/// описании. Поэтому запуск без посредника — тот же замер со всеми
/// проверками, только без второго страхующего процесса.
enum Keeper {
    /// Сколько ждать блокировки каталога, которую посредник отпускает перед запуском сторожа.
    static let lockWait: UInt64 = 2_000_000_000

    static func run(_ arguments: [String]) -> Int32? {
        guard let pid = value(of: "--pid", in: arguments).flatMap({ Int32($0) }),
            let words = value(of: "--token", in: arguments)?.split(separator: ",").compactMap({ UInt32($0) }), words.count == 8,
            let maximum = Suspension.limit(value(of: "--max", in: arguments)),
            let directory = value(of: "--app-directory", in: arguments).map({ URL(fileURLWithPath: $0) })
        else { return nil }
        setlinebuf(stdout)
        signal(SIGPIPE, SIG_IGN)
        let token = ProcessToken(pid: pid, pidVersion: Int32(bitPattern: words[7]), words: words)
        let opened: InstanceAccess.Opened
        switch InstanceAccess.open(directory) {
        case .success(let value): opened = value
        case .failure(let refusal):
            print("result=refused")
            print("reason=\(refusal.reason)")
            return 2
        }
        guard case .own(let owned) = OwnershipVerifier(inspector: SystemProcessInspector(), currentUserID: getuid()).check(opened.record),
            owned.token == token
        else {
            print("result=refused")
            print("reason=the token is not the token of the process in the instance record")
            return 2
        }
        // Исключительная блокировка каталога — на своём описании; дескриптор
        // открыт до конца процесса.
        let deadline = ProcessWatch.now() + lockWait
        while flock(opened.directory, LOCK_EX | LOCK_NB) != 0 {
            guard ProcessWatch.now() < deadline else {
                print("result=busy")
                print("reason=another measurement or recovery holds the application directory")
                return 2
            }
            usleep(10_000)
        }
        // Процесс, приостановленный до замера, сторож не трогает. Состояние —
        // уже под блокировкой: пока сторож её ждал, его мог приостановить другой замер.
        switch ProcessWatch.state(of: token) {
        case .stopped:
            print("result=already_stopped")
            return 2
        case .gone:
            print("result=gone")
            return 2
        case .running:
            break
        }
        return Watch(token: token, maximum: maximum, pausePoint: value(of: "--pause-at", in: arguments)).run()
    }

    final class Watch {
        enum Phase {
            case waiting
            case suspended
        }

        static let deadlineTimer: UInt = 1

        let token: ProcessToken
        let maximum: Double
        let pausePoint: String?
        let loop = EventLoop()
        var phase = Phase.waiting
        /// Сигналы, пришедшие, пока сторож стоял в тестовой точке.
        var deferred: [Int32] = []

        init(token: ProcessToken, maximum: Double, pausePoint: String?) {
            self.token = token
            self.maximum = maximum
            self.pausePoint = pausePoint
        }

        func run() -> Int32 {
            // Сигнал тестовой точки регистрируется сразу: ранний сигнал не теряется.
            for number in [SIGINT, SIGTERM, SIGHUP, SIGUSR1] { loop.signal(number) }
            // Тот ли это экземпляр: токен по PID должен совпасть с переданным.
            guard case .success(let current) = SystemProcessInspector().token(forPID: token.pid), current == token else {
                print("result=instance_changed")
                return 2
            }
            let commands = LineReader(0)
            loop.read(0)
            print("armed")
            while true {
                var events = loop.next()
                events = deferred.map { .signal($0) } + events
                deferred = []
                for event in events {
                    switch event {
                    case .readable:
                        for line in commands.take() {
                            switch line.trimmingCharacters(in: .whitespaces) {
                            case "stop": if let code = stop() { return code }
                            case "resume": return resume(because: "command")
                            default: break
                            }
                        }
                        if commands.isFinished { return resume(because: "measurer_gone") }
                    case .signal(SIGUSR1):
                        break
                    case .signal:
                        return resume(because: "signal")
                    case .timer:
                        return resume(because: "deadline")
                    case .exited:
                        break
                    }
                }
            }
        }

        /// Тестовая точка: сторож сообщает о ней и ждёт `SIGUSR1`.
        func pause(_ point: String) {
            guard point == pausePoint else { return }
            print("point=\(point)")
            while true {
                for event in loop.next() {
                    if event == .signal(SIGUSR1) { return }
                    if case .signal(let number) = event { deferred.append(number) }
                }
            }
        }

        /// Приостановка; `nil` — процесс приостановлен и сторож ждёт дальше.
        func stop() -> Int32? {
            guard phase == .waiting else { return nil }
            // Сообщение — до отправки: посредник знает, что приостановка возможна.
            print("stop_announced")
            pause("stop-announced")
            // Посредник уже завершился — приостанавливать незачем.
            if isCommandChannelClosed() { return resume(because: "measurer_gone") }
            let sentAt = ProcessWatch.now()
            switch ProcessWatch.send(SIGSTOP, to: token) {
            case .gone:
                print("result=gone")
                return 3
            case .failed(let code):
                print("result=stop_failed")
                print("reason=SIGSTOP failed with errno \(code)")
                return 3
            case .delivered:
                break
            }
            // С этого момента процесс должен быть возобновлён, что бы ни случилось дальше.
            phase = .suspended
            loop.timer(Self.deadlineTimer, after: UInt64(maximum * 1_000_000_000))
            pause("stop-sent")
            let seen = ProcessWatch.awaitState(.stopped, of: token, timeout: Suspension.confirmation)
            guard seen.state == .stopped else {
                if seen.state == .gone {
                    print("result=gone")
                    return 3
                }
                print("result=stop_unconfirmed")
                return resume(because: "stop_unconfirmed")
            }
            print("suspended_at_ns=\(sentAt)")
            print("stopped_seen_at_ns=\(seen.at)")
            pause("stopped")
            return nil
        }

        /// Закрыт ли канал команд: посредник завершился.
        func isCommandChannelClosed() -> Bool {
            var poller = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
            return poll(&poller, 1, 0) > 0 && poller.revents & Int16(POLLHUP) != 0
        }

        func resume(because reason: String) -> Int32 {
            guard phase == .suspended else {
                print("result=not_suspended")
                return 0
            }
            print("resumed_by=\(reason)")
            let code = Suspension.resumeConfirmed(token, label: "resumed")
            pause("cont-sent")
            return code
        }
    }
}
