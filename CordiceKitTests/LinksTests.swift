import XCTest
@testable import CordiceKit

final class LinksTests: XCTestCase {
    private var saved: String?

    override func setUp() {
        super.setUp()
        saved = CordiceLinks.serverTemplate
        CordiceLinks.serverTemplate = nil
    }

    override func tearDown() {
        CordiceLinks.serverTemplate = saved
        super.tearDown()
    }

    func testBuildsWithTheDefaultTemplate() {
        XCTAssertEqual(CordiceLinks.profileURL("alina"), "https://crdc.xyz/alina")
        XCTAssertEqual(CordiceLinks.profileURL("@alina"), "https://crdc.xyz/alina")
        XCTAssertEqual(CordiceLinks.profileLabel("alina"), "crdc.xyz/alina")
        XCTAssertEqual(CordiceLinks.profilePrefix(), "crdc.xyz/")
    }

    func testEmptyServerTemplateMeansTheDefault() {
        CordiceLinks.serverTemplate = ""
        XCTAssertEqual(CordiceLinks.profileURL("alina"), "https://crdc.xyz/alina")
    }

    func testParsesCordiceLinks() {
        XCTAssertEqual(CordiceLinks.path(of: "https://crdc.xyz/alina"), "alina")
        XCTAssertEqual(CordiceLinks.path(of: "crdc.xyz/@alina"), "alina")
        XCTAssertEqual(CordiceLinks.path(of: "crdc.xyz/+AbC123"), "+AbC123")
        XCTAssertEqual(CordiceLinks.path(of: "https://cordice.org/@alina/"), "alina")
        XCTAssertEqual(CordiceLinks.path(of: "app.cordice.org/i/abc"), "i/abc")
        XCTAssertEqual(CordiceLinks.path(of: "https://www.cordice.org/news/42"), "news/42")
        XCTAssertEqual(CordiceLinks.path(of: "cordice://i/abc"), "i/abc")
        XCTAssertEqual(CordiceLinks.path(of: "cordice://open?path=alina"), "alina")
        XCTAssertEqual(CordiceLinks.path(of: "cordice://open?path=%2BAbCdEf1234"), "+AbCdEf1234")
        XCTAssertNil(CordiceLinks.path(of: "cordice://open?path=" + String(repeating: "a", count: 81)))
        XCTAssertNil(CordiceLinks.path(of: "cordice://login?token=cdq_x"))
        XCTAssertNil(CordiceLinks.path(of: "https://example.com/alina"))
        XCTAssertNil(CordiceLinks.path(of: "https://crdc.xyz/"))
        XCTAssertNil(CordiceLinks.path(of: "alina.dice"))
    }

    func testPersonalAddresses() {
        CordiceLinks.serverTemplate = "https://{username}.dice"
        XCTAssertEqual(CordiceLinks.profileURL("alina"), "https://alina.dice")
        XCTAssertEqual(CordiceLinks.profileLabel("alina"), "alina.dice")
        XCTAssertEqual(CordiceLinks.profilePrefix(), "")
        XCTAssertEqual(CordiceLinks.path(of: "alina.dice"), "alina")
        XCTAssertEqual(CordiceLinks.path(of: "https://alina.dice/news/42"), "alina/news/42")
        XCTAssertNil(CordiceLinks.path(of: "a.b.dice"))
        XCTAssertEqual(CordiceLinks.path(of: "crdc.xyz/bob"), "bob")
    }

    func testInviteCodes() {
        XCTAssertEqual(CordiceLinks.inviteCode("crdc.xyz/+abc123"), "abc123")
        XCTAssertEqual(CordiceLinks.inviteCode("+abc123"), "abc123")
        XCTAssertEqual(CordiceLinks.inviteCode("https://app.cordice.org/i/abc123/"), "abc123")
        XCTAssertEqual(CordiceLinks.inviteCode(" abc123 "), "abc123")
        XCTAssertNil(CordiceLinks.inviteCode("  "))
    }
}
