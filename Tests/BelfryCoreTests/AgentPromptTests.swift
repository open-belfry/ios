import XCTest
@testable import BelfryCore

/// SPEC 19.78: an agent's prompt (open-belfry/server docs/belfry-agents.md §12).
final class AgentPromptTests: XCTestCase {
    private let agent = String(repeating: "ab", count: 32)

    private func api() throws -> BelfryAPI {
        BelfryAPI(config: .defaults(domain: "example.org"), signer: try LocalSigner(secret: Keys.generateSecret()), session: StubBelfry.session())
    }

    func testParseAndLength() {
        XCTAssertEqual(AgentPrompt.parse(["prompt": "Hi", "max": 4000, "editable": true]), AgentPrompt(prompt: "Hi", max: 4000, editable: true))
        XCTAssertEqual(AgentPrompt.parse(["prompt": ""])?.max, 4000)
        XCTAssertNil(AgentPrompt.parse(["max": 4000]))
        XCTAssertNil(AgentPrompt.parse(nil))
        // the server counts the trimmed text's code points
        XCTAssertEqual(AgentPrompt.length("  héllo 👋\n"), 7)
        XCTAssertEqual(AgentPrompt.trimmed("\n x \n"), "x")
    }

    func testRead() async throws {
        StubBelfry.reset()
        StubBelfry.enqueue(200, #"{"prompt":"Keep the rota.","max":4000,"editable":true}"#)
        let s = try await api().agentPrompt(agent)
        XCTAssertEqual(s, .here(AgentPrompt(prompt: "Keep the rota.")))
        let asked = try XCTUnwrap(StubBelfry.take())
        XCTAssertEqual(asked.method, "GET")
        XCTAssertTrue(asked.url.hasSuffix("/api/v1/agents/\(agent)/prompt"))
        XCTAssertTrue(asked.authorization.hasPrefix("Nostr "))
    }

    func testNotRunHere() async throws {
        StubBelfry.reset()
        StubBelfry.enqueue(404, #"{"error":"not_run_here"}"#)
        let s = try await api().agentPrompt(agent)
        XCTAssertEqual(s, .notRunHere)
    }

    func testSaveTrimsAndMapsErrors() async throws {
        StubBelfry.reset()
        StubBelfry.enqueue(200, #"{"prompt":"New words","max":4000,"editable":true}"#)
        let s = try await api().setAgentPrompt(agent, prompt: "  New words \n")
        XCTAssertEqual(s, .here(AgentPrompt(prompt: "New words")))
        let asked = try XCTUnwrap(StubBelfry.take())
        XCTAssertEqual(asked.method, "POST")
        XCTAssertTrue(asked.body.contains(#""prompt":"New words""#))
        StubBelfry.reset()
        StubBelfry.enqueue(403, #"{"error":"not_owner","message":"server text"}"#)
        do {
            _ = try await api().setAgentPrompt(agent, prompt: "x")
            XCTFail("no error")
        } catch {
            XCTAssertEqual((error as? ApiError)?.code, "not_owner")
            XCTAssertEqual(BelfryAPI.promptSaveLine(error), BelfryAPI.agentPromptErrors["not_owner"])
        }
        XCTAssertEqual(BelfryAPI.promptSaveLine(ApiError("network", 0, "offline")), BelfryAPI.promptNotSaved)
    }

    func testKeptStateRoundTrips() throws {
        for s in [AgentPromptState.here(AgentPrompt(prompt: "a")), .notRunHere] {
            let d = try JSONEncoder().encode(s)
            XCTAssertEqual(try JSONDecoder().decode(AgentPromptState.self, from: d), s)
        }
    }
}
