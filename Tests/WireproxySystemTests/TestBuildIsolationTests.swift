import Foundation
import Testing
import TestSupport
import WireproxySystem

/// Изоляция тестовой сборки приложения: каталог приложения и известные файлы.
@Suite struct TestBuildIsolationTests {
    /// Два независимых временных расположения: «временное» и «штатное».
    struct Layout {
        let temporary = try! TemporaryDirectory(prefix: "wpm-isolation-tmp")
        let home = try! TemporaryDirectory(prefix: "wpm-isolation-home")

        var root: String { SystemProcessInspector.canonicalPath(of: temporary.url.path)! }
        var standard: String { home.url.appendingPathComponent("Library/Application Support/WireproxyManager").path }

        func directory(_ name: String, in base: TemporaryDirectory? = nil) throws -> URL {
            let url = (base ?? temporary).url.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        func check(_ path: String?) -> Result<String, TestBuildIsolation.Failure> {
            TestBuildIsolation.appDirectory(path: path, temporaryRoots: [root], standardDirectory: standard)
        }
    }

    @Test func separateTemporaryDirectoryIsAcceptedInCanonicalForm() throws {
        let layout = Layout()
        let directory = try layout.directory("app")

        // Путь задан через символическую ссылку системы; результат — канонический.
        #expect(!directory.path.hasPrefix("/private/"))
        #expect(layout.check(directory.path) == .success(layout.root + "/app"))
        #expect(layout.check(directory.path + "/") == .success(layout.root + "/app"))
    }

    @Test func missingOrRelativePathIsRefused() {
        let layout = Layout()
        #expect(layout.check(nil) == .failure(.notSet))
        #expect(layout.check("") == .failure(.notSet))
        #expect(layout.check("tmp/app") == .failure(.notAbsolute))
    }

    @Test func pathThatIsNotAnExistingDirectoryIsRefused() throws {
        let layout = Layout()
        let file = layout.temporary.url.appendingPathComponent("file")
        try Data("x".utf8).write(to: file)

        #expect(layout.check(layout.temporary.url.appendingPathComponent("missing").path) == .failure(.notADirectory))
        #expect(layout.check(file.path) == .failure(.notADirectory))
    }

    @Test func directoryOutsideTemporaryLocationsIsRefused() throws {
        let layout = Layout()
        let outside = try layout.directory("elsewhere", in: layout.home)

        #expect(layout.check(outside.path) == .failure(.notTemporary))
        // Само расположение временных файлов — не отдельный каталог.
        #expect(layout.check(layout.root) == .failure(.notTemporary))
        // Корень содержит штатный каталог приложения.
        #expect(layout.check("/") == .failure(.overlapsStandardDirectory))
    }

    @Test func symbolicLinkIsResolvedBeforeTheCheck() throws {
        let layout = Layout()
        let standard = URL(fileURLWithPath: layout.standard, isDirectory: true)
        try FileManager.default.createDirectory(at: standard, withIntermediateDirectories: true)
        let outside = try layout.directory("elsewhere", in: layout.home)
        let toStandard = layout.temporary.url.appendingPathComponent("link-to-standard")
        let toOutside = layout.temporary.url.appendingPathComponent("link-outside")
        try FileManager.default.createSymbolicLink(at: toStandard, withDestinationURL: standard)
        try FileManager.default.createSymbolicLink(at: toOutside, withDestinationURL: outside)

        // Ссылка лежит во временном расположении, а ведёт в штатный каталог приложения.
        #expect(layout.check(toStandard.path) == .failure(.overlapsStandardDirectory))
        #expect(layout.check(toStandard.path + "/Logs") == .failure(.notADirectory))
        #expect(layout.check(toOutside.path) == .failure(.notTemporary))
    }

    @Test func directoryOverlappingTheStandardOneIsRefused() throws {
        let layout = Layout()
        let directory = try layout.directory("app")
        let inside = try layout.directory("app/nested")
        let canonical = layout.root + "/app"

        // Штатный каталог ещё не создан, но лежал бы внутри проверяемого.
        let nestedStandard = directory.appendingPathComponent("Library/Application Support/WireproxyManager").path
        #expect(
            TestBuildIsolation.appDirectory(path: directory.path, temporaryRoots: [layout.root], standardDirectory: nestedStandard)
                == .failure(.overlapsStandardDirectory))
        // Проверяемый каталог — сам штатный либо лежит внутри него.
        #expect(
            TestBuildIsolation.appDirectory(path: directory.path, temporaryRoots: [layout.root], standardDirectory: directory.path)
                == .failure(.overlapsStandardDirectory))
        #expect(
            TestBuildIsolation.appDirectory(path: inside.path, temporaryRoots: [layout.root], standardDirectory: canonical)
                == .failure(.overlapsStandardDirectory))
    }

    @Test func directoryOfAnotherUserIsRefused() {
        // `/usr/bin` принадлежит другому пользователю.
        #expect(
            TestBuildIsolation.appDirectory(path: "/usr/bin", temporaryRoots: ["/usr"], standardDirectory: "/nonexistent/standard")
                == .failure(.notOwnedByUser))
    }

    @Test func systemTemporaryLocationsAreCanonical() {
        let roots = TestBuildIsolation.systemTemporaryRoots()
        #expect(roots.contains("/private/tmp"))
        #expect(roots.count == 2)
        #expect(roots.allSatisfy { $0.hasPrefix("/private/") && !$0.hasSuffix("/") })
    }

    // MARK: - Известные файлы

    static let contents = Data("[Interface]\n# artificial test configuration\n".utf8)

    @Test func fileWithTheExpectedContentsIsKnown() throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.url.appendingPathComponent("test-config.ini")
        try Self.contents.write(to: file)
        let expected = TestBuildIsolation.sha256(Self.contents)
        let canonical = try #require(SystemProcessInspector.canonicalPath(of: file.path))

        #expect(expected.count == 64)
        // Сумма пустых данных известна заранее.
        #expect(TestBuildIsolation.sha256(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        let known = try #require(TestBuildIsolation.knownFile(path: file.path, expectedSHA256: expected))
        #expect(known.path == canonical)
        #expect(known.contents == Self.contents)
        #expect(TestBuildIsolation.knownFile(path: file.path, expectedSHA256: expected.uppercased())?.path == canonical)
    }

    @Test func fileWithOtherContentsIsNotKnown() throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.url.appendingPathComponent("test-config.ini")
        try Data("[Interface]\nPrivateKey = something else\n".utf8).write(to: file)
        let expected = TestBuildIsolation.sha256(Self.contents)

        #expect(TestBuildIsolation.knownFile(path: file.path, expectedSHA256: expected) == nil)
        // Без ожидаемой суммы известных файлов нет.
        #expect(TestBuildIsolation.knownFile(path: file.path, expectedSHA256: nil) == nil)
        #expect(TestBuildIsolation.knownFile(path: file.path, expectedSHA256: "") == nil)
        #expect(TestBuildIsolation.knownFile(path: temporary.url.appendingPathComponent("missing").path, expectedSHA256: expected) == nil)
        #expect(TestBuildIsolation.knownFile(path: temporary.url.path, expectedSHA256: expected) == nil)
    }

    @Test func testStubIsKnownByItsContentsAndNotByItsName() throws {
        let fake = try FakeWireproxyInstallation()
        let expected = TestBuildIsolation.sha256(try Data(contentsOf: fake.executableURL))
        let links = try TemporaryDirectory()

        let known = try #require(TestBuildIsolation.knownFile(path: fake.executableURL.path, expectedSHA256: expected))
        #expect(known.path == fake.canonicalExecutablePath)

        // Ссылка на заглушку разрешается: известен сам файл, а не ссылка.
        let toStub = links.url.appendingPathComponent("stub-link")
        try FileManager.default.createSymbolicLink(at: toStub, withDestinationURL: fake.executableURL)
        #expect(TestBuildIsolation.knownFile(path: toStub.path, expectedSHA256: expected)?.path == fake.canonicalExecutablePath)

        // Имя как у заглушки, а ведёт ссылка к другой программе.
        let impostor = links.url.appendingPathComponent("FakeWireproxy")
        try FileManager.default.createSymbolicLink(at: impostor, withDestinationURL: URL(fileURLWithPath: "/bin/sleep"))
        #expect(TestBuildIsolation.knownFile(path: impostor.path, expectedSHA256: expected) == nil)
    }
}
