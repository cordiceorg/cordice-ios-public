import XCTest
@testable import CordiceKit

final class SchemaLayerTests: XCTestCase {
    func testClientLayerIsTheHighestSchemaLayer() {
        XCTAssertGreaterThanOrEqual(SchemaLayer.client, 6)
    }

    func testParsesServerRange() {
        let message = "Слой 7 не поддерживается: сервер принимает слои 1–6. Обновите приложение"
        XCTAssertEqual(SchemaLayer.supportedRange(fromMessage: message), 1...6)
        XCTAssertNil(SchemaLayer.supportedRange(fromMessage: "что-то другое"))
    }

    func testFallbackOnlyDownwards() {
        let older = RpcError(code: 400, type: "LAYER_INVALID", message: "Слой 6 не поддерживается: сервер принимает слои 1–4. Обновите приложение", method: "rpc.initConnection")
        XCTAssertEqual(SchemaLayer.fallback(after: older, current: 6), 4)
        let newer = RpcError(code: 400, type: "LAYER_INVALID", message: "Слой 1 не поддерживается: сервер принимает слои 3–9. Обновите приложение", method: "rpc.initConnection")
        XCTAssertNil(SchemaLayer.fallback(after: newer, current: 1))
        let other = RpcError(code: 400, type: "INPUT_INVALID", message: "1–4", method: "x")
        XCTAssertNil(SchemaLayer.fallback(after: other, current: 6))
    }
}

final class PushPayloadTests: XCTestCase {
    func testApnsBlob() throws {
        let json = #"{"t":"msg","c":"1234567890123456789","m":"42","s":false,"n":"Алина","b":"Привет","g":"77"}"#
        let userInfo: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "Cordice", "body": "Новое сообщение"], "mutable-content": 1],
            "p": Data(json.utf8).base64EncodedString(),
        ]
        let p = try XCTUnwrap(PushPayload(userInfo: userInfo))
        XCTAssertEqual(p.kind, .message)
        XCTAssertEqual(p.conversationID, 1_234_567_890_123_456_789)
        XCTAssertEqual(p.serverID, 77)
        XCTAssertEqual(p.title, "Алина")
        XCTAssertEqual(p.text, "Привет")
        XCTAssertFalse(p.silent)
    }

    func testFlatAndE2EE() throws {
        let p = try XCTUnwrap(PushPayload(userInfo: ["t": "msg", "c": 10, "e": 1, "s": true]))
        XCTAssertEqual(p.conversationID, 10)
        XCTAssertTrue(p.e2ee)
        XCTAssertTrue(p.silent)
        XCTAssertEqual(p.text, "Зашифрованное сообщение")
        XCTAssertEqual(PushPayload(userInfo: ["t": "missed", "c": "5", "n": "Боря"])?.text, "Пропущенный звонок")
        XCTAssertNil(PushPayload(userInfo: ["aps": [String: Any]()]))
    }

    /// The VoIP push (`{"aps":{}, "p": …}`) and `call_end`.
    func testCalls() throws {
        let ring = #"{"t":"call","c":"10","u":"7","n":"Боря","i":"99","v":true,"s":false}"#
        let p = try XCTUnwrap(PushPayload(userInfo: ["aps": [String: Any](), "p": Data(ring.utf8).base64EncodedString()]))
        XCTAssertEqual(p.kind, .call)
        XCTAssertEqual(p.callID, 99)
        XCTAssertEqual(p.callerID, 7)
        XCTAssertTrue(p.video)
        let end = try XCTUnwrap(PushPayload(userInfo: ["t": "call_end", "c": "10", "i": "99", "s": true]))
        XCTAssertEqual(end.kind, .callEnd)
        XCTAssertEqual(end.callID, 99)
        XCTAssertEqual(end.text, "")
    }
}

final class FormatTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tashkent") ?? .current
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min)) ?? Date()
    }

    func testPlural() {
        XCTAssertEqual(RuFormat.plural(1, "участник", "участника", "участников"), "участник")
        XCTAssertEqual(RuFormat.plural(3, "участник", "участника", "участников"), "участника")
        XCTAssertEqual(RuFormat.plural(11, "участник", "участника", "участников"), "участников")
        XCTAssertEqual(RuFormat.plural(21, "участник", "участника", "участников"), "участник")
        XCTAssertEqual(RuFormat.plural(25, "участник", "участника", "участников"), "участников")
    }

    func testDays() {
        let now = date(2026, 10, 15, 18)
        XCTAssertEqual(RuFormat.day(date(2026, 10, 15, 9), now: now, calendar: calendar), "Сегодня")
        XCTAssertEqual(RuFormat.day(date(2026, 10, 14, 23), now: now, calendar: calendar), "Вчера")
        XCTAssertEqual(RuFormat.day(date(2026, 9, 12), now: now, calendar: calendar), "12 сентября")
        XCTAssertEqual(RuFormat.day(date(2025, 9, 12), now: now, calendar: calendar), "12 сентября 2025")
        XCTAssertEqual(RuFormat.time(date(2026, 10, 15, 9, 5), calendar: calendar), "09:05")
        XCTAssertEqual(RuFormat.listTime(date(2026, 10, 13), now: now, calendar: calendar), "вт")
        XCTAssertEqual(RuFormat.listTime(date(2026, 9, 2), now: now, calendar: calendar), "02.09")
    }

    func testInitialsAndTones() {
        XCTAssertEqual(RuFormat.initials("Алина Ким"), "АК")
        XCTAssertEqual(RuFormat.initials("Nord"), "N")
        XCTAssertEqual(RuFormat.initials("  "), "?")
        XCTAssertEqual(AvatarTone(serverColor: 1).palette, 7)
        XCTAssertEqual(AvatarTone(serverColor: 8).palette, 3)
        XCTAssertEqual(AvatarTone(serverColor: 0).palette, 7)
    }
}
