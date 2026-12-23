import XCTest
@testable import CordiceKit

final class SealedConversationsTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "sealed-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testSealIsKeptAcrossLaunches() {
        let d = freshDefaults()
        let a = SealedConversations(defaults: d)
        XCTAssertFalse(a.contains(42))
        a.seal(42)
        a.seal(0)
        XCTAssertTrue(a.contains(42))
        XCTAssertFalse(a.contains(0))
        XCTAssertTrue(SealedConversations(defaults: d).contains(42))
    }

    func testContentCallsNameTheirChat() {
        var send = Cordice_V1_SendMessageRequest()
        send.conversationID = 7
        XCTAssertEqual(SealedConversations.target(of: send), 7)

        var edit = Cordice_V1_EditMessageRequest()
        edit.conversationID = 8
        XCTAssertEqual(SealedConversations.target(of: edit), 8)

        var react = Cordice_V1_ReactRequest()
        react.conversationID = 9
        XCTAssertEqual(SealedConversations.target(of: react), 9)

        var forward = Cordice_V1_ForwardMessagesRequest()
        forward.fromConversationID = 1
        forward.toConversationID = 10
        XCTAssertEqual(SealedConversations.target(of: forward), 10)

        var upload = Cordice_V1_InitUploadRequest()
        upload.conversationID = 11
        XCTAssertEqual(SealedConversations.target(of: upload), 11)

        var history = Cordice_V1_GetHistoryRequest()
        history.conversationID = 12
        XCTAssertNil(SealedConversations.target(of: history))
    }

    func testClientRefusesPlainTextIntoSealedChat() async {
        let id = Int64.max - Int64.random(in: 1...1_000_000)
        SealedConversations.shared.seal(id)
        let client = RpcClient(
            options: RpcOptions(
                url: URL(string: "wss://example.invalid/rpc")!,
                client: ClientInfo(appVersion: "test", deviceModel: "XCTest", systemVersion: "17.0")
            ),
            credentials: nil
        )
        do {
            _ = try await client.send(conversationID: id, body: "hello", nonce: "n")
            XCTFail("sent into a sealed chat")
        } catch let e as RpcError {
            XCTAssertEqual(e.type, RpcError.ClientType.sealed)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}
