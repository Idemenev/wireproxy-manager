import Testing
import wpm_measure

/// `wpm-measure ip` (ревью Polish №2, замечание 2): адрес разбирает
/// системный парсер, сравнивается нормальная форма.
@Suite struct AddressNormalizationTests {
    @Test func validAddressesAreNormalized() {
        #expect(Observation.normalizedAddress("203.0.113.5") == "203.0.113.5")
        #expect(Observation.normalizedAddress("2001:DB8:0:0:0:0:0:1") == "2001:db8::1")
        #expect(Observation.normalizedAddress("2001:db8::1") == "2001:db8::1")
    }

    /// Регрессия (ревью Polish №3): IPv4-mapped IPv6 — тот же адрес IPv4.
    @Test func anIPv4MappedAddressIsTheIPv4Address() {
        #expect(Observation.normalizedAddress("::ffff:203.0.113.5") == "203.0.113.5")
        #expect(Observation.normalizedAddress("::FFFF:cb00:7105") == "203.0.113.5")
        // Не IPv4-mapped: остаётся IPv6.
        #expect(Observation.normalizedAddress("::203.0.113.5") != "203.0.113.5")
        #expect(Observation.normalizedAddress("64:ff9b::203.0.113.5") != "203.0.113.5")
    }

    @Test(arguments: ["2001:db8:::1", "999.1.1.1", "<html>", "", "203.0.113", "203.0.113.5 ", "::ffff:zz", "198.51. 100.7"])
    func otherTextIsNotAnAddress(text: String) {
        #expect(Observation.normalizedAddress(text) == nil)
    }
}
