import Foundation
import XCTest
@testable import taskboard

final class T3CodeClientTests: XCTestCase {
    func testParsesProjectsSkippingDeletedOnes() {
        let payload: [String: Any] = ["projects": [
            ["id": "p1", "title": "taskboard", "workspaceRoot": "/repo", "deletedAt": NSNull()],
            ["id": "p2", "title": "old", "workspaceRoot": "/old", "deletedAt": "2026-01-01T00:00:00Z"],
        ]]

        XCTAssertEqual(T3Parsing.projects(from: payload), [
            T3Project(id: "p1", title: "taskboard", workspaceRoot: "/repo"),
        ])
    }

    func testExtractsPairingCodeFromNoisyCLIOutput() {
        let output = """
        [1018/170204.599743:ERROR:electron] noise
        {
          "id": "abc",
          "credential": "R4V83UC88NSF",
          "label": "Taskboard"
        }
        trailing log line
        """

        XCTAssertEqual(T3Parsing.pairingCode(fromCLIOutput: output), "R4V83UC88NSF")
    }

    func testExtractsAuthorizationCodeFromRedirect() {
        let redirect = "http://127.0.0.1:47123/taskboard/callback?code=abc_123&state=s&iss=http%3A%2F%2F127.0.0.1%3A3773"
        XCTAssertEqual(T3Parsing.authorizationCode(fromRedirect: redirect), "abc_123")
    }

    func testPKCEChallengeMatchesRFC7636Example() {
        XCTAssertEqual(
            T3Parsing.pkceChallenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
    }

    func testReadsJSONRPCMessageFromEventStream() {
        let body = Data("event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}\n\n".utf8)
        let message = T3Parsing.rpcMessage(from: body, contentType: "text/event-stream", id: 7)
        XCTAssertEqual(message?["id"] as? Int, 7)
    }

    func testToolErrorsSurfaceTheirMessage() {
        let message: [String: Any] = ["result": [
            "isError": true,
            "content": [["type": "text", "text": "{\"code\":\"not_found\",\"message\":\"Thread not found.\"}"]],
        ]]

        XCTAssertThrowsError(try T3Parsing.toolResult(from: message)) { error in
            XCTAssertEqual(error as? T3CodeError, .toolFailed("Thread not found."))
        }
    }
}
