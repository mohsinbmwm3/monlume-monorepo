import XCTest
@testable import MonLume

final class WireMoneyTests: XCTestCase {
    struct Box: Codable { var amountMinor: WireMinor }
    func decode(_ json: String) throws -> Box { try JSONDecoder().decode(Box.self, from: Data(json.utf8)) }

    func testRoundTripUsesString() throws {
        let data = try JSONEncoder().encode(Box(amountMinor: WireMinor(Money(paise: 9_413_000))))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"amountMinor":"9413000"}"#)
        XCTAssertEqual(try decode(#"{"amountMinor":"-250"}"#).amountMinor.money, Money(paise: -250))
    }
    func testRejectsNumbersAndMalformedOrOutOfRange() {
        for j in [#"{"amountMinor":9413000}"#, #"{"amountMinor":"12.5"}"#, #"{"amountMinor":""}"#, #"{"amountMinor":"1e3"}"#,
                  #"{"amountMinor":"100000000000001"}"#, #"{"amountMinor":"9999999999999999999"}"#, #"{"amountMinor":" 5"}"#] {
            XCTAssertThrowsError(try decode(j), j)
        }
        XCTAssertNoThrow(try decode(#"{"amountMinor":"100000000000000"}"#))
    }
}
