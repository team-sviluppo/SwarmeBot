@testable import CompanionCore
import XCTest

final class WebhookExampleTests: XCTestCase {
    private func trigger(_ json: String) throws -> WebhookTrigger {
        try JSONDecoder().decode(WebhookTrigger.self, from: Data(json.utf8))
    }

    func testAChannelHookDecodesWithoutABot() throws {
        let hook = try trigger(#"{"id":"w","endpointId":"wh_x","name":"Ordini","prompt":"p","groupId":"g1","runOn":"maus","enabled":true}"#)
        XCTAssertNil(hook.botId)
        XCTAssertEqual(hook.groupId, "g1")
    }

    func testTheSampleRequestCarriesTheKeyAndTheEventHeaderOnlyWhenFiltered() throws {
        let plain = try trigger(#"{"id":"w","endpointId":"wh_x","name":"n","prompt":"p","botId":"b","enabled":true}"#)
        let curl = WebhookExample.curl(plain, endpointUrl: "https://srv/hooks/wh_x", secret: "whsec_k")
        XCTAssertTrue(curl.hasPrefix("curl -X POST 'https://srv/hooks/wh_x'"))
        XCTAssertTrue(curl.contains("-H 'Authorization: Bearer whsec_k'"))
        XCTAssertFalse(curl.contains("X-Webhook-Event"))
        XCTAssertTrue(curl.contains(#"-d '{"event": "order.created","#), curl)
        XCTAssertTrue(WebhookExample.curl(plain, endpointUrl: "u", secret: nil).contains("Bearer <API_KEY>"))

        let filtered = try trigger(#"{"id":"w","endpointId":"wh_x","name":"n","prompt":"p","botId":"b","enabled":true,"eventTypes":["push"]}"#)
        XCTAssertTrue(WebhookExample.curl(filtered, endpointUrl: "u", secret: "s").contains("-H 'X-Webhook-Event: push'"))
        // the sample body is valid JSON with that event
        let body = try JSONSerialization.jsonObject(with: Data(WebhookExample.payload(filtered).utf8)) as? [String: Any]
        XCTAssertEqual(body?["event"] as? String, "push")
    }

    func testAChannelInputSendsTheChannelAndNoBot() {
        var input = WebhookInput(name: "n", prompt: "p", botId: "", enabled: true)
        input.groupId = "g1"
        XCTAssertEqual(input.json["groupId"] as? String, "g1")
        XCTAssertNil(input.json["botId"])
        XCTAssertNil(input.json["runOn"])
        XCTAssertEqual(WebhookInput(name: "n", prompt: "p", botId: "b", enabled: true).json["botId"] as? String, "b")
    }
}
