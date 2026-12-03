import Foundation
import Testing
import WireproxyCore

/// Сборка строк вывода из датаграмм (R-14; data-model.md `LineAssembler.pending`,
/// `LineAssembler.skipping`): строка — до перевода строки; текст не меняется;
/// строка длиннее 65 536 байт заменяется одним сообщением; остаток при
/// завершении процесса сохраняется.
@Suite struct LineAssemblerTests {
    static func text(_ string: String) -> LineAssembler.Line { .text(Data(string.utf8)) }

    @Test func aLineWrittenInSeveralDatagramsIsOneRecord() {
        var assembler = LineAssembler()
        #expect(assembler.append(Data("panic: runtime ".utf8)).isEmpty)
        #expect(assembler.append(Data("error\ngoroutine 1".utf8)) == [Self.text("panic: runtime error")])
        #expect(assembler.append(Data(" [running]:\nmain.main()\n".utf8)) == [Self.text("goroutine 1 [running]:"), Self.text("main.main()")])
        #expect(assembler.pending.isEmpty)
    }

    @Test func aLineWithALostPartIsKeptAsReceived() {
        // Средняя датаграмма потеряна: остаток соединяется с началом другой строки.
        var assembler = LineAssembler()
        _ = assembler.append(Data("first par".utf8))
        #expect(assembler.append(Data("next line\n".utf8)) == [Self.text("first parnext line")])
    }

    @Test func textIsNotChanged() {
        // Не UTF-8, возврат каретки, табуляция, управляющие знаки — как получены.
        let bytes = Data([0xFF, 0xFE, 0x41, 0x0D, 0x09, 0x00, 0x1B, 0x42])
        var assembler = LineAssembler()
        #expect(assembler.append(bytes + Data([0x0A])) == [.text(bytes)])
    }

    @Test func aLineOfExactlyTheLimitIsKept() {
        var assembler = LineAssembler()
        let line = Data(repeating: 0x61, count: LineAssembler.limit)
        #expect(assembler.append(line.prefix(40_000)).isEmpty)
        #expect(assembler.append(line.dropFirst(40_000) + Data([0x0A])) == [.text(line)])
    }

    @Test func aLongerLineIsReplacedByOneMessageAndTheNextLineIsKept() {
        var assembler = LineAssembler()
        let long = Data(repeating: 0x61, count: LineAssembler.limit + 1)
        // Предел превышен на середине строки: одно сообщение, остаток до перевода строки пропускается.
        #expect(assembler.append(long.prefix(60_000)).isEmpty)
        #expect(assembler.append(long.dropFirst(60_000)) == [.omitted])
        #expect(assembler.skipping)
        #expect(assembler.pending.isEmpty)
        #expect(assembler.append(Data(repeating: 0x62, count: 100_000)).isEmpty)
        #expect(assembler.append(Data("tail\nnext\n".utf8)) == [Self.text("next")])
        #expect(!assembler.skipping)
    }

    @Test func everyLongLineSeparatedByANewlineGivesItsOwnMessage() {
        var assembler = LineAssembler()
        let long = Data(repeating: 0x61, count: LineAssembler.limit + 10)
        #expect(assembler.append(long + Data([0x0A]) + long + Data([0x0A]) + Data("ok\n".utf8)) == [.omitted, .omitted, Self.text("ok")])
    }

    @Test func memoryStaysWithinTheLimit() {
        var assembler = LineAssembler()
        for _ in 0..<10 { _ = assembler.append(Data(repeating: 0x61, count: 50_000)) }
        #expect(assembler.pending.count <= LineAssembler.limit)
    }

    @Test func theRestIsKeptWhenTheProcessEnds() {
        var assembler = LineAssembler()
        _ = assembler.append(Data("fatal error: unexpected".utf8))
        #expect(assembler.finish() == [Self.text("fatal error: unexpected")])
        #expect(assembler.pending.isEmpty)
        #expect(assembler.finish().isEmpty)
    }

    @Test func aSkippedLineGivesNoRecordAtTheEnd() {
        var assembler = LineAssembler()
        #expect(assembler.append(Data(repeating: 0x61, count: LineAssembler.limit + 1)) == [.omitted])
        #expect(assembler.finish().isEmpty)
        #expect(!assembler.skipping)
    }
}
