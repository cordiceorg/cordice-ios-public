import XCTest
@testable import CordiceKit

final class LoginDestinationTests: XCTestCase {
    func testUzbekPhoneFormats() {
        for raw in ["+998 90 123 45 67", "998901234567", "90 123 45 67", "901234567", "+998 (90) 123-45-67", "00998901234567"] {
            XCTAssertEqual(LoginDestination(raw), .phone("+998901234567"), raw)
        }
        XCTAssertEqual(LoginDestination("901234567")?.display, "+998 90 123 45 67")
    }

    func testOtherCountries() {
        XCTAssertEqual(LoginDestination("+7 916 123-45-67"), .phone("+79161234567"))
        XCTAssertEqual(LoginDestination("+7 916 123-45-67")?.display, "+79161234567")
    }

    func testRejectsGarbage() {
        XCTAssertNil(LoginDestination(""))
        XCTAssertNil(LoginDestination("   "))
        XCTAssertNil(LoginDestination("12345"))
        XCTAssertNil(LoginDestination("+1234567890123456"))
        XCTAssertNil(LoginDestination("абв"))
        XCTAssertNil(LoginDestination("no-at.example.com"))
    }

    func testEmail() {
        XCTAssertEqual(LoginDestination("  Alina@Mail.COM "), .email("alina@mail.com"))
        XCTAssertEqual(LoginDestination("a.b+c@sub.example.org")?.wireValue, "a.b+c@sub.example.org")
        XCTAssertTrue(LoginDestination("you@mail.com")?.isEmail ?? false)
        XCTAssertNil(LoginDestination("you@mail"))
        XCTAssertNil(LoginDestination("@mail.com"))
        XCTAssertNil(LoginDestination("you @mail.com"))
        XCTAssertNil(LoginDestination("a@b@c.com"))
    }

    func testUsernameRules() {
        XCTAssertEqual(UsernameRules.sanitize("Alina.Kim_99!"), "alina.kim_99")
        XCTAssertEqual(UsernameRules.sanitize("привет"), "")
        XCTAssertEqual(UsernameRules.sanitize(String(repeating: "a", count: 40)).count, UsernameRules.maxLength)
        XCTAssertEqual(UsernameRules.slug(fromName: "Алина Ким"), "alina.kim")
        XCTAssertEqual(UsernameRules.slug(fromName: "  Щука  Шукрат "), "schuka.shukrat")
    }
}
