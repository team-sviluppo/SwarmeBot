import CompanionCore
@testable import SwarmeKit
import XCTest

/// A bot working in a channel or in an automation's chat shows nothing in the chat that is open,
/// and an automation that starts does not take that chat's place on screen.
@MainActor
final class WorkingElsewhereTests: XCTestCase {
    private func bot(thread: String, working: String? = nil, tasks: [String] = []) throws -> Bot {
        let busy = working == nil ? "" : #","busy":true,"activity":"working","workingThreadId":"\#(working!)""#
        let list = tasks.map { #"{"threadId":"\#($0)","title":"\#($0)","createdAt":1}"# }.joined(separator: ",")
        let json = """
        {"id":"b1","threadId":"\(thread)","name":"Alfa","title":"","description":"","notifications":true,"color":"red",
         "unread":false,"modelSelection":{"instanceId":"i1","model":"m1"},"createdAt":1\(busy),"tasks":[\(list)]}
        """
        return try JSONDecoder().decode(Bot.self, from: Data(json.utf8))
    }

    private func room(thread: String) throws -> Room {
        let json = #"{"id":"g1","threadId":"\#(thread)","name":"Team","memberIds":["b1"],"defaultResponder":{"kind":"everyone"},"bulletin":"","unread":false,"createdAt":1}"#
        return try JSONDecoder().decode(Room.self, from: Data(json.utf8))
    }

    func testWorkIsShownOnlyInTheConversationItRunsIn() throws {
        let model = AppModel()
        model.state.rooms = [try room(thread: "room-t")]
        let inChannel = try bot(thread: "t1", working: "room-t")
        XCTAssertTrue(model.isBusy(inChannel), "still busy: a message waits for the turn")
        XCTAssertFalse(model.isWorkingHere(inChannel))
        XCTAssertEqual(model.workingElsewhere(inChannel).channel, "Team")

        let inAnotherChat = try bot(thread: "t1", working: "auto-t")
        XCTAssertFalse(model.isWorkingHere(inAnotherChat))
        XCTAssertTrue(model.workingElsewhere(inAnotherChat).busy)
        XCTAssertNil(model.workingElsewhere(inAnotherChat).channel)

        XCTAssertTrue(model.isWorkingHere(try bot(thread: "t1", working: "t1")))
        XCTAssertFalse(model.workingElsewhere(try bot(thread: "t1", working: "t1")).busy)
        XCTAssertFalse(model.isWorkingHere(try bot(thread: "t1")))
    }

    func testAnEngineThatDoesNotSayWhereCountsAsHere() throws {
        let model = AppModel()
        let json = #"{"id":"b1","threadId":"t1","name":"Alfa","title":"","description":"","notifications":true,"color":"red","unread":false,"modelSelection":{"instanceId":"i1","model":"m1"},"createdAt":1,"busy":true}"#
        XCTAssertTrue(model.isWorkingHere(try JSONDecoder().decode(Bot.self, from: Data(json.utf8))))
    }

    func testAnAutomationStartingKeepsTheChatOnScreen() async throws {
        let model = AppModel()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingStub.self]
        RecordingStub.requests = []
        model.client = CompanionClient(connection: Connection(name: "Test", host: "engine.invalid", port: 80),
                                       token: nil, session: URLSession(configuration: configuration))
        model.state.bots = [try bot(thread: "t1", tasks: ["t1"])]
        model.selection = .bot("b1")

        // the engine opens the run's chat and makes it live, then the run starts in it
        let moved = Frame.bot(try bot(thread: "auto-t", working: "auto-t", tasks: ["auto-t", "t1"]))
        model.rememberChatOnScreen(before: moved)
        model.state.apply(moved)
        let run = try JSONDecoder().decode(RoutineRun.self, from: Data(
            #"{"id":"r1","botId":"b1","status":"running","threadId":"auto-t","startedAt":\#(Date().timeIntervalSince1970 * 1000)}"#.utf8))
        await model.show(run: run)
        XCTAssertEqual(RecordingStub.requests, ["POST /api/bots/b1/tasks/t1"], "back to the chat that was open")
        XCTAssertEqual(model.selection, .bot("b1"))

        // someone looking at another conversation is not moved
        RecordingStub.requests = []
        model.selection = .room("g1")
        model.rememberChatOnScreen(before: Frame.bot(try bot(thread: "auto-2", working: "auto-2", tasks: ["auto-2", "t1"])))
        await model.show(run: run)
        XCTAssertEqual(model.selection, .room("g1"))
        XCTAssertTrue(RecordingStub.requests.isEmpty)
    }
}

private final class RecordingStub: URLProtocol {
    nonisolated(unsafe) static var requests: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                                           headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
