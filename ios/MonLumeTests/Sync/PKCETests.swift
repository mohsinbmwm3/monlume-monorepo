import XCTest
@testable import MonLume

final class PKCETests: XCTestCase {
    func testChallengeMatchesRFC7636Vector() {
        // RFC 7636 appendix B.
        XCTAssertEqual(PKCE.challenge(forVerifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }
    func testRandomVerifiersAreValidAndUnique() {
        let a = PKCE.randomURLSafe(), b = PKCE.randomURLSafe()
        XCTAssertTrue(PKCE.isValidVerifier(a)); XCTAssertNotEqual(a, b)
    }
}
