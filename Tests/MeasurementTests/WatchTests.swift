import CoreServices
import Foundation
import Testing
import wpm_measure

/// Наблюдение контрольного прогона (T145): что утилита наблюдает и как
/// печатает. На диск она не пишет (правила исходников), вердикта у неё нет.
@Suite struct WatchTests {
    @Test func watchedDirectoriesCoverTheApplicationAndItsSystemLocations() {
        let home = URL(fileURLWithPath: "/Users/tester")
        let paths = Watch.watchedDirectories(home: home, temporary: URL(fileURLWithPath: "/private/var/folders/xx/T")).map(\.path)
        #expect(
            paths == [
                "/Users/tester/Library/Application Support/WireproxyManager", "/Users/tester/Library/Preferences",
                "/Users/tester/Library/Caches", "/Users/tester/Library/Saved Application State", "/Users/tester/Library/HTTPStorages",
                "/private/var/folders/xx/T",
            ])
    }

    @Test func eventLineNamesEveryChange() {
        let flags = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved)
        #expect(Watch.line(time: 42, flags: flags, path: "/tmp/x") == "event 42 created,removed /tmp/x")
        #expect(Watch.line(time: 7, flags: 0, path: "/tmp/y") == "event 7 other /tmp/y")
    }

    /// Регрессия (ревью Polish №1, замечание 2): события, отброшенные системой,
    /// и требование пересканировать каталог — разрыв наблюдения.
    @Test func droppedEventsAndRescansAreGaps() {
        for flag in [
            kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagUserDropped, kFSEventStreamEventFlagKernelDropped,
            kFSEventStreamEventFlagEventIdsWrapped,
        ] {
            #expect(Watch.isGap(FSEventStreamEventFlags(flag)))
        }
        #expect(!Watch.isGap(FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)))
    }

    /// Регрессия (замечание 2): разрыв либо неудавшийся снимок памяти — наблюдение неполно.
    @Test func gapsAndFailedHeapSnapshotsMakeTheObservationIncomplete() {
        #expect(Watch.completeness(gaps: 0, heapFailures: 0, heapRequested: true, snapshots: 3) == "complete")
        #expect(Watch.completeness(gaps: 1, heapFailures: 0, heapRequested: true, snapshots: 3) == "incomplete")
        #expect(Watch.completeness(gaps: 0, heapFailures: 1, heapRequested: true, snapshots: 3) == "incomplete")
        #expect(Watch.completeness(gaps: 0, heapFailures: 0, heapRequested: true, snapshots: 0) == "incomplete")
        #expect(Watch.completeness(gaps: 0, heapFailures: 0, heapRequested: false, snapshots: 0) == "complete")
    }

    /// Регрессия (ревью Polish №1, замечание 10): вывод — только в свежий
    /// приватный файл пользователя вне репозитория.
    @Test func theOutputMustBeAFreshPrivateFileOutsideARepository() {
        func problem(
            regular: Bool = true, owned: Bool = true, mode: UInt16 = 0o600, size: Int64 = 0, links: Int = 1, inside: Bool = false
        ) -> String? {
            Watch.outputProblem(isRegularFile: regular, ownedByUser: owned, mode: mode, size: size, links: links, insideRepository: inside)
        }
        #expect(problem() == nil)
        #expect(problem(regular: false) != nil)
        #expect(problem(owned: false) != nil)
        #expect(problem(mode: 0o644) != nil)
        #expect(problem(mode: 0o640) != nil)
        #expect(problem(size: 12) != nil)
        #expect(problem(links: 2) != nil)
        #expect(problem(inside: true) != nil)
    }

    /// Регрессия (ревью Polish №2, замечание 5): режим 0600 не защищает от
    /// унаследованного расширенного списка доступа — такой файл не подходит.
    @Test func anOutputFileWithAnAccessControlListIsRefused() {
        #expect(
            Watch.outputProblem(
                isRegularFile: true, ownedByUser: true, mode: 0o600, size: 0, links: 1, insideRepository: false, hasExtendedACL: true)
                != nil)
    }
}
