import Testing
import wpm_measure

/// Вердикт замера готовности после запуска (SC-008, T144): логика приёмки
/// инструмента, без запуска приложения.
@Suite struct ReadyVerdictTests {
    @Test func everyRunWithinTheBudgetPasses() {
        let readings: [Double?] = Array(repeating: 0.4, count: 9) + [2.0]
        let verdict = ReadyTimer.verdict(readings, runs: 10)
        #expect(verdict.result == .pass)
        #expect(verdict.worst == 2.0)
    }

    @Test func oneRunOverTheBudgetFails() {
        let readings: [Double?] = Array(repeating: 0.4, count: 9) + [2.001]
        #expect(ReadyTimer.verdict(readings, runs: 10).result == .fail)
    }

    @Test func aRunWithoutTheIconFails() {
        let readings: [Double?] = Array(repeating: 0.4, count: 9) + [nil]
        #expect(ReadyTimer.verdict(readings, runs: 10).result == .fail)
    }

    /// Ложный PASS исключён: замеров меньше, чем запусков, — не засчитано.
    @Test func fewerReadingsThanRunsAreNotCounted() {
        #expect(ReadyTimer.verdict(Array(repeating: 0.4, count: 9), runs: 10).result == .notCounted)
        #expect(ReadyTimer.verdict([], runs: 10).result == .notCounted)
        #expect(ReadyTimer.verdict([], runs: 0).result == .notCounted)
    }

    /// Провал виден, даже если замер прерван раньше: оставшиеся запуски его не отменят.
    @Test func aFailureIsReportedEvenIfTheSeriesStoppedEarly() {
        #expect(ReadyTimer.verdict([0.4, 3.0], runs: 10).result == .fail)
    }

    /// Регрессия (ревью Polish №1, замечание 1): значок, наблюдение которого
    /// не подтверждено токеном того же экземпляра после чтения, в зачёт не идёт.
    @Test func anObservationNotConfirmedForTheSameInstanceIsNotCounted() {
        #expect(ReadyTimer.reading(launchedAt: 1_000_000_000, observedAt: 1_400_000_000, sameInstance: false) == nil)
    }

    /// Подтверждающий: замер — разность монотонных отметок от момента перед запуском.
    @Test func theReadingIsTheMonotonicIntervalFromJustBeforeTheLaunch() {
        #expect(ReadyTimer.reading(launchedAt: 1_000_000_000, observedAt: 3_400_000_000, sameInstance: true) == 2.4)
        #expect(ReadyTimer.reading(launchedAt: 5_000_000_000, observedAt: 4_000_000_000, sameInstance: true) == nil)
    }

    /// Регрессия (ревью Polish №2, замечание 8): срок ожидания проверяется
    /// до запуска приложения — конечный, положительный и представимый в
    /// наносекундах вместе с конечной отметкой.
    @Test func anUnrepresentableTimeoutIsRefusedBeforeTheLaunch() {
        for text in ["inf", "-inf", "nan", "1e30", "0", "-1", "x"] {
            #expect(ReadyTimer.parsedTimeout(text) == nil, "\(text)")
        }
        #expect(ReadyTimer.parsedTimeout(nil) == 10)
        #expect(ReadyTimer.parsedTimeout("2.5") == 2.5)
        #expect(ReadyTimer.parsedTimeout("3600") == 3600)
    }
}
