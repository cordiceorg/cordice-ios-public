import UserNotifications
import XCTest
@testable import CordiceKit

/// Push payloads «как в Telegram»: the author, the chat kind and title, the photos, the badge, and
/// `t: read` (read on another device). The payload format: cordice-service notifications.rs.
final class PushMessageTests: XCTestCase {
    private func blob(_ json: String, aps: [String: Any] = ["mutable-content": 1]) -> [AnyHashable: Any] {
        ["aps": aps, "p": Data(json.utf8).base64EncodedString()]
    }

    func testGroupMessage() throws {
        let json = #"{"t":"msg","c":"1234567890123456789","m":"42","s":false,"u":"7","k":"group","n":"Алина","av":"https://cdn.cordice.org/a/7.webp","ti":"Дизайн","ca":"https://cdn.cordice.org/g/1.webp","b":"Привет","badge":5}"#
        let p = try XCTUnwrap(PushPayload(userInfo: blob(json)))
        XCTAssertEqual(p.kind, .message)
        XCTAssertEqual(p.conversationID, 1_234_567_890_123_456_789)
        XCTAssertEqual(p.messageID, 42)
        XCTAssertEqual(p.authorID, 7)
        XCTAssertEqual(p.chatKind, .group)
        XCTAssertEqual(p.senderName, "Алина")
        XCTAssertEqual(p.chatTitle, "Дизайн")
        XCTAssertEqual(p.avatarURL, URL(string: "https://cdn.cordice.org/a/7.webp"))
        XCTAssertEqual(p.chatPhotoURL, URL(string: "https://cdn.cordice.org/g/1.webp"))
        XCTAssertEqual(p.badge, 5)
        XCTAssertTrue(p.isGroup)
        XCTAssertTrue(p.canReply)
        XCTAssertEqual(p.relevance, 0.6)
        XCTAssertEqual(p.text, "Привет")
    }

    func testDirectMessage() throws {
        let json = #"{"t":"msg","c":"10","m":"11","s":true,"u":"7","k":"dm","n":"Боря","b":"Ок"}"#
        let p = try XCTUnwrap(PushPayload(userInfo: blob(json)))
        XCTAssertEqual(p.chatKind, .dm)
        XCTAssertNil(p.chatTitle)
        XCTAssertNil(p.avatarURL)
        XCTAssertNil(p.badge)
        XCTAssertFalse(p.isGroup)
        XCTAssertTrue(p.canReply)
        XCTAssertTrue(p.silent)
        XCTAssertEqual(p.relevance, 1)
    }

    func testServerChannelAndBroadcast() throws {
        let channel = try XCTUnwrap(PushPayload(userInfo: blob(#"{"t":"msg","c":"20","m":"21","k":"server_channel","ti":"общий","g":"3","n":"Вика"}"#)))
        XCTAssertEqual(channel.chatKind, .serverChannel)
        XCTAssertEqual(channel.serverID, 3)
        XCTAssertTrue(channel.isGroup)
        XCTAssertEqual(channel.relevance, 0.3)
        let broadcast = try XCTUnwrap(PushPayload(userInfo: blob(#"{"t":"msg","c":"30","m":"31","k":"broadcast","ti":"Новости"}"#)))
        XCTAssertEqual(broadcast.chatKind, .broadcast)
        XCTAssertTrue(broadcast.isGroup)
    }

    /// E2EE: `e: 1` and nothing else — no reply from the notification (it would go out as plain text).
    func testE2eeHasNothingToShowOrReply() throws {
        let p = try XCTUnwrap(PushPayload(userInfo: blob(#"{"t":"msg","c":"40","m":"41","e":1,"s":false,"badge":2}"#)))
        XCTAssertTrue(p.e2ee)
        XCTAssertNil(p.senderName)
        XCTAssertNil(p.authorID)
        XCTAssertNil(p.chatKind)
        XCTAssertFalse(p.canReply)
        XCTAssertEqual(p.badge, 2)
        XCTAssertEqual(p.text, "Зашифрованное сообщение")
        let secret = try XCTUnwrap(PushPayload(userInfo: blob(#"{"t":"msg","c":"40","m":"41","k":"secret","n":"Боря"}"#)))
        XCTAssertFalse(secret.canReply)
    }

    /// `read`: a background push (`content-available`, `aps.badge`), shows nothing.
    func testReadElsewhere() throws {
        let json = #"{"t":"read","c":"1234567890123456789","m":"99","badge":0}"#
        let p = try XCTUnwrap(PushPayload(userInfo: blob(json, aps: ["content-available": 1, "badge": 0])))
        XCTAssertEqual(p.kind, .read)
        XCTAssertEqual(p.conversationID, 1_234_567_890_123_456_789)
        XCTAssertEqual(p.messageID, 99)
        XCTAssertEqual(p.badge, 0)
        XCTAssertFalse(p.canReply)
        XCTAssertEqual(p.text, "")
        // The same keys at the top level (no `p`).
        let flat = try XCTUnwrap(PushPayload(userInfo: ["t": "read", "c": "5", "m": "6"]))
        XCTAssertEqual(flat.kind, .read)
        XCTAssertNil(flat.badge)
    }

    func testOddValuesAreIgnored() throws {
        let json = #"{"t":"msg","c":"1","m":"2","k":"chatroom","ti":"","av":"/media/a.webp","ca":"javascript:alert(1)","badge":-3}"#
        let p = try XCTUnwrap(PushPayload(userInfo: blob(json)))
        XCTAssertNil(p.chatKind)
        XCTAssertNil(p.chatTitle)
        XCTAssertNil(p.avatarURL)
        XCTAssertNil(p.chatPhotoURL)
        XCTAssertEqual(p.badge, 0)
        XCTAssertFalse(p.isGroup)
    }

    /// Calls keep reading `u` as the caller.
    func testCallerIsStillTheAuthorKey() throws {
        let p = try XCTUnwrap(PushPayload(userInfo: ["t": "call", "c": "10", "u": "7", "i": "99"]))
        XCTAssertEqual(p.callerID, 7)
        XCTAssertEqual(p.authorID, 7)
    }

    func testCategories() {
        let ids = Set(PushCategory.all.map(\.identifier))
        XCTAssertEqual(ids, [PushCategory.message, PushCategory.secretMessage])
        let message = PushCategory.all.first { $0.identifier == PushCategory.message }
        XCTAssertEqual(message?.actions.map(\.identifier), [PushCategory.replyAction, PushCategory.readAction])
        XCTAssertTrue(message?.actions.first is UNTextInputNotificationAction)
        let secret = PushCategory.all.first { $0.identifier == PushCategory.secretMessage }
        XCTAssertEqual(secret?.actions.map(\.identifier), [PushCategory.readAction])
    }
}
