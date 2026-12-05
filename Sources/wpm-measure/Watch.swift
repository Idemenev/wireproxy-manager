import CoreServices
import Foundation

/// Наблюдение контрольного прогона отсутствия телеметрии (R-19, SC-023, T145):
///
///   wpm-measure watch [--heap-pid <PID>] [--heap-interval <секунды>]
///
/// Печатает каждое событие файловой системы — создание, изменение,
/// переименование, удаление — в каталоге приложения, в домене настроек, в
/// каталогах кеша, сохранённого состояния и временных файлов (FSEvents, прав
/// администратора не нужно). Файл, созданный и удалённый в ходе прогона,
/// остаётся в напечатанных событиях. С `--heap-pid` каждые `--heap-interval`
/// секунд (по умолчанию 5) печатает состав памяти процесса по системной
/// утилите `heap`: имена типов, число объектов и размеры, без содержимого
/// памяти.
///
/// Наблюдение идёт до Control-C; перед остановкой накопленные события
/// доставляются. На диск утилита не пишет: вывод перенаправляется в новый
/// пустой файл с правами только для пользователя вне репозитория — иначе
/// утилита отказывается работать (в событиях могут быть имена рабочих файлов
/// пользователя). Разрывы наблюдения (`gap …`) и неудавшиеся снимки памяти
/// (`heap N … failed`) отмечаются; итог `observation=incomplete` — прогон не
/// засчитывается. Вердикта нет: события сверяет человек с
/// contracts/storage.md, состав памяти — с описью data-model.md.
package enum Watch {
    static let usage = "wpm-measure watch [--heap-pid <PID>] [--heap-interval <seconds>]"

    /// Каталоги наблюдения для пользователя с домашним каталогом `home` и
    /// каталогом временных файлов `temporary`.
    package static func watchedDirectories(home: URL, temporary: URL) -> [URL] {
        let library = home.appendingPathComponent("Library")
        return [
            library.appendingPathComponent("Application Support/WireproxyManager"),
            library.appendingPathComponent("Preferences"),
            library.appendingPathComponent("Caches"),
            library.appendingPathComponent("Saved Application State"),
            library.appendingPathComponent("HTTPStorages"),
            temporary,
        ]
    }

    /// Строка события: монотонная отметка в наносекундах, изменения, путь.
    package static func line(time: UInt64, flags: FSEventStreamEventFlags, path: String) -> String {
        let names: [(FSEventStreamEventFlags, String)] = [
            (FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated), "created"),
            (FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved), "removed"),
            (FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed), "renamed"),
            (FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified), "modified"),
            (FSEventStreamEventFlags(kFSEventStreamEventFlagItemInodeMetaMod), "metadata"),
            (FSEventStreamEventFlags(kFSEventStreamEventFlagItemChangeOwner), "owner"),
            (FSEventStreamEventFlags(kFSEventStreamEventFlagItemXattrMod), "xattr"),
            (FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs), "rescan"),
        ]
        let found = names.filter { flags & $0.0 != 0 }.map(\.1)
        return "event \(time) \(found.isEmpty ? "other" : found.joined(separator: ",")) \(path)"
    }

    /// Разрыв наблюдения: система отбросила события либо требует пересканировать
    /// каталог — какие изменения были, неизвестно.
    package static func isGap(_ flags: FSEventStreamEventFlags) -> Bool {
        let gaps = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                | kFSEventStreamEventFlagEventIdsWrapped)
        return flags & gaps != 0
    }

    /// Итог полноты наблюдения: `complete` — разрывов нет и каждый
    /// запрошенный снимок памяти снят; иначе `incomplete`, и прогон не
    /// засчитывается.
    package static func completeness(gaps: Int, heapFailures: Int, heapRequested: Bool, snapshots: Int) -> String {
        gaps == 0 && heapFailures == 0 && (!heapRequested || snapshots > 0) ? "complete" : "incomplete"
    }

    /// Чем не подходит файл вывода; `nil` — подходит: обычный пустой файл
    /// пользователя с правами только для него, без расширенного списка
    /// доступа (в том числе унаследованного), одна ссылка, вне репозитория.
    package static func outputProblem(
        isRegularFile: Bool, ownedByUser: Bool, mode: UInt16, size: Int64, links: Int, insideRepository: Bool,
        hasExtendedACL: Bool = false
    ) -> String? {
        if !isRegularFile { return "the output is not a regular file" }
        if !ownedByUser { return "the output file belongs to another user" }
        if mode & 0o077 != 0 { return "the output file is accessible to other users" }
        if size != 0 { return "the output file is not new: it is not empty" }
        if links != 1 { return "the output file has other links" }
        if insideRepository { return "the output file is inside a repository" }
        if hasExtendedACL { return "the output file has an access control list" }
        return nil
    }

    /// Проверка стандартного вывода: физический путь файла — с раскрытыми
    /// символическими ссылками — не внутри репозитория.
    static func checkOutput() -> String? {
        var info = stat()
        guard fstat(STDOUT_FILENO, &info) == 0 else { return "the output cannot be examined" }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        var inside = true
        if fcntl(STDOUT_FILENO, F_GETPATH, &buffer) == 0, let resolved = realpath(buffer, nil) {
            var directory = URL(fileURLWithPath: String(cString: resolved)).deletingLastPathComponent()
            free(resolved)
            inside = false
            while directory.path != "/" {
                if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) { inside = true }
                directory = directory.deletingLastPathComponent()
            }
        }
        return outputProblem(
            isRegularFile: info.st_mode & S_IFMT == S_IFREG, ownedByUser: info.st_uid == getuid(), mode: UInt16(info.st_mode & 0o7777),
            size: Int64(info.st_size), links: Int(info.st_nlink), insideRepository: inside,
            hasExtendedACL: InstanceAccess.hasExtendedACL(STDOUT_FILENO))
    }

    /// Вывод строками целиком: события и снимки памяти приходят из разных очередей.
    final class Output: @unchecked Sendable {
        let lock = NSLock()
        var events = 0
        var gaps = 0
        func write(_ text: String, event: Bool = false, gap: Bool = false) {
            lock.lock()
            defer { lock.unlock() }
            FileHandle.standardOutput.write(Data((text + "\n").utf8))
            if event { events += 1 }
            if gap { gaps += 1 }
        }
    }

    /// Наблюдение целиком: таймер снимков и остановка — в главной очереди.
    final class Session: @unchecked Sendable {
        let stream: FSEventStreamRef
        let queue: DispatchQueue
        let output: Output
        var snapshots = 0
        var heapFailures = 0
        var heapRequested = false
        var timer: DispatchSourceTimer?

        init(stream: FSEventStreamRef, queue: DispatchQueue, output: Output) {
            self.stream = stream
            self.queue = queue
            self.output = output
        }

        func startHeap(pid: Int32, interval: Double) {
            heapRequested = true
            let source = DispatchSource.makeTimerSource(queue: .main)
            source.schedule(deadline: .now(), repeating: interval)
            source.setEventHandler { [self] in snapshot(pid: pid) }
            source.resume()
            timer = source
        }

        /// Снимок состава памяти утилитой `heap`: сводка по типам, без содержимого.
        func snapshot(pid: Int32) {
            snapshots += 1
            let heap = Process()
            heap.executableURL = URL(fileURLWithPath: "/usr/bin/heap")
            heap.arguments = ["-s", "\(pid)"]
            let pipe = Pipe()
            heap.standardOutput = pipe
            heap.standardError = pipe
            heap.standardInput = FileHandle.nullDevice
            var text = ""
            var started = false
            if (try? heap.run()) != nil {
                started = true
                text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                heap.waitUntilExit()
            }
            let failed = !started || heap.terminationStatus != 0 || text.isEmpty
            if failed { heapFailures += 1 }
            let lines = text.split(separator: "\n").map { "heap \(snapshots) \($0)" }
            let status = started ? "exit=\(heap.terminationStatus)" : "exit=not-started"
            output.write(
                (["heap \(snapshots) time_ns=\(ProcessWatch.now())"] + lines + ["heap \(snapshots) \(status)\(failed ? " failed" : "")"])
                    .joined(separator: "\n"))
        }

        func finish() {
            timer?.cancel()
            // Накопленные события доставляются до остановки потока.
            FSEventStreamFlushSync(stream)
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            queue.sync {}
            let completeness = Watch.completeness(
                gaps: output.gaps, heapFailures: heapFailures, heapRequested: heapRequested, snapshots: snapshots)
            output.write(
                "stopped_ns=\(ProcessWatch.now())\nevents=\(output.events)\ngaps=\(output.gaps)\nheap_snapshots=\(snapshots)"
                    + "\nheap_failures=\(heapFailures)\nobservation=\(completeness)")
            exit(0)
        }
    }

    static func run(_ arguments: [String]) -> Int32? {
        var heapPID: Int32?
        if let text = value(of: "--heap-pid", in: arguments) {
            guard let pid = Int32(text), pid > 0 else { return nil }
            heapPID = pid
        }
        let interval = value(of: "--heap-interval", in: arguments).map { Double($0) } ?? 5
        guard let interval, interval >= 1 else { return nil }
        // Вывод — только в свежий приватный файл вне репозитория: в событиях
        // могут быть имена рабочих файлов пользователя.
        if let problem = checkOutput() {
            FileHandle.standardError.write(Data("wpm-measure watch: refused: \(problem)\n".utf8))
            return 2
        }
        let output = Output()
        let manager = FileManager.default
        let directories = watchedDirectories(home: manager.homeDirectoryForCurrentUser, temporary: manager.temporaryDirectory)
        output.write(directories.map { "watched=\($0.path)" }.joined(separator: "\n"))

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(output).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let output = Unmanaged<Output>.fromOpaque(info).takeUnretainedValue()
            let names = unsafeBitCast(paths, to: NSArray.self)
            for index in 0..<count {
                let gap = Watch.isGap(flags[index])
                let text = Watch.line(time: ProcessWatch.now(), flags: flags[index], path: names[index] as? String ?? "?")
                output.write(gap ? "gap " + text : text, event: true, gap: gap)
            }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        guard
            let stream = FSEventStreamCreate(
                nil, callback, &context, directories.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1, flags)
        else {
            output.write("result=refused reason=the file system events cannot be watched")
            return 2
        }
        let queue = DispatchQueue(label: "wpm-measure.watch")
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            output.write("result=refused reason=the file system events stream did not start\nobservation=incomplete")
            return 2
        }
        output.write("started_ns=\(ProcessWatch.now())")
        FileHandle.standardError.write(Data("wpm-measure watch: press Control-C to stop\n".utf8))
        let session = Session(stream: stream, queue: queue, output: output)
        if let heapPID { session.startHeap(pid: heapPID, interval: interval) }

        // Control-C завершает наблюдение: сигнал обрабатывается в главной очереди, а не прерывает вывод.
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler { session.finish() }
        interrupt.resume()
        dispatchMain()
    }
}
