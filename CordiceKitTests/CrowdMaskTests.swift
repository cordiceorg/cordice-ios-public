import XCTest
@testable import CordiceKit

/// The same cases as the server's, the web's and Android's masking tests (cordice-docs/crowd-testing.md).
final class CrowdMaskTests: XCTestCase {
    func testMasksContactsTokensAndCodes() {
        XCTAssertEqual(CrowdMask.line("sent to Ali@Example.com."), "sent to [email].")
        XCTAssertEqual(CrowdMask.line("phone=+998901234567&x=1"), "phone=[phone]&x=1")
        XCTAssertEqual(CrowdMask.line("Authorization: Bearer cda_abc"), "Authorization: Bearer [token]")
        XCTAssertEqual(CrowdMask.line("refresh=cdr_8f7a6b5c4d3e2f1a0b9c8d7e6f5a4b3c"), "refresh=[token]")
        XCTAssertEqual(CrowdMask.line("verify code 123456 ok"), "verify code [code] ok")
        XCTAssertEqual(CrowdMask.line("код: 4821"), "код: [code]")
    }

    func testLeavesOrdinaryLinesAlone() {
        for line in [
            "12:01:02 ChatStore: opened conversation 7342",
            "3   Cordice   0x0000000102f3c8a4 $s7Cordice4ChatV4body + 132",
            "Token refresh succeeded",
            "build 21, version 0.2.1",
        ] {
            XCTAssertEqual(CrowdMask.line(line), line)
        }
    }
}
