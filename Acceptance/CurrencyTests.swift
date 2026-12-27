import Foundation
import Testing
@testable import HubCore

@Suite struct CurrencyTests {
    static let xml = "<Cube time='2026-12-24'>" + ["USD": 1.0695, "JPY": 173.21, "GBP": 0.83718, "AUD": 1.6412, "NZD": 1.9855, "CHF": 0.9249, "CNY": 7.1433, "HKD": 8.3825, "INR": 99.3505, "KRW": 1427.52, "THB": 36.267].map { "<Cube currency='\($0.key)' rate='\($0.value)'/>" }.joined() + "</Cube>"
    let rates = Rates(xml: xml)!

    @Test(arguments: [("100 usd", "153.45"), ("100usd to aud", "153.45"), ("usd 100", "153.45"), ("us$100", "153.45"), ("$100 usd", "153.45"), ("$100", "65.17"), ("$100 in yen", "10554"), ("€20 to $", "32.82"), ("20 euros in aud", "32.82"),
                      ("20€", "32.82"), ("1,000 yen", "9.48"), ("¥1000", "9.48"), ("1.5k gbp to aud", "2940.59"), ("20 pounds to aud", "39.21"), ("£20", "39.21"), ("usd to aud", "1.53"), ("100 usd aud", "153.45"), ("50*2 usd", "153.45"),
                      ("100 usd to eu", "153.45"), ("100 usd to", "153.45"), ("50 us dollars", "76.73"), ("100 aud in pounds", "51.01"), ("1 krw to aud", "0.00115")])
    func converts(input: String, expected: String) throws {
        let q = try #require(Currency.question(input))
        #expect(Currency.answers(q, rates).first?.copy == expected)
    }

    @Test(arguments: ["", "usd", "100", "20 pounds", "20 pounds to kg", "5 miles in km", "usd to nothing", "hello to aud", "3 blind mice", "a to b", "13068 v16", "task pay 100 usd", "$", "to", "१०० usd", "100 usd in the bank", "10 to 20", "2026-12-27"])
    func leavesTheRestAlone(input: String) { #expect(Currency.question(input) == nil) }

    @Test func aNameThatCouldBeAFileStillSearches() throws {
        #expect(try #require(Currency.question("2 try")).isPlain == false)
        #expect(try #require(Currency.question("$2")).isPlain)
    }

    @Test func badDownloadsAreRefused() {
        #expect(Rates(xml: "<html>Service unavailable</html>") == nil)
        #expect(Rates(xml: Self.xml.replacingOccurrences(of: "'1.6412'", with: "'0'")) == nil)
        #expect(Rates(xml: String(Self.xml.prefix(120))) == nil)
    }

    @Test func oldRatesSaySo() {
        #expect(rates.note(today: Day("2026-12-27")!) == "ECB rate, 24 Dec")
        #expect(rates.note(today: Day("2027-01-10")!).contains("out of date"))
    }
}
