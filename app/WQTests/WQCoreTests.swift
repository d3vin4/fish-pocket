import XCTest
@testable import DshIOS

@MainActor
final class WQCoreTests: XCTestCase {
    func testCustomProfilesKeepIndependentState() async {
        let registry = WQProviderRegistry.shared
        let first = WQProviderProfile(kind: .custom, name: "Server 1", endpoint: "https://one.example/v1", model: "model-a")
        let second = WQProviderProfile(kind: .custom, name: "Server 2", endpoint: "https://two.example/v1", model: "model-b")
        registry.add(first)
        registry.add(second)
        defer { registry.delete(first.id); registry.delete(second.id) }

        XCTAssertNotEqual(registry.profiles.first { $0.id == first.id }?.endpoint,
                          registry.profiles.first { $0.id == second.id }?.endpoint)
        XCTAssertNotEqual(first.id, second.id)
    }

    func testSelectingProviderUpdatesImmediately() {
        let registry = WQProviderRegistry.shared
        let first = WQProviderProfile(kind: .custom, name: "A", endpoint: "https://a.example/v1", model: "a")
        let second = WQProviderProfile(kind: .custom, name: "B", endpoint: "https://b.example/v1", model: "b")
        registry.add(first)
        registry.add(second)
        defer { registry.delete(first.id); registry.delete(second.id) }

        registry.select(first.id)
        XCTAssertEqual(registry.selectedID, first.id)
        XCTAssertEqual(registry.selected?.endpoint, "https://a.example/v1")
        XCTAssertEqual(registry.profiles.first(where: { $0.id == first.id })?.enabled, true)

        registry.select(second.id)
        XCTAssertEqual(registry.selectedID, second.id)
        XCTAssertEqual(registry.selected?.endpoint, "https://b.example/v1")
        XCTAssertEqual(registry.profiles.first(where: { $0.id == first.id })?.enabled, false)
        XCTAssertEqual(registry.profiles.first(where: { $0.id == second.id })?.enabled, true)
    }

    func testUpdatingModelKeepsOtherProfiles() {
        let registry = WQProviderRegistry.shared
        let first = WQProviderProfile(kind: .custom, name: "Keep", endpoint: "https://keep.example/v1", model: "m1")
        let second = WQProviderProfile(kind: .custom, name: "Other", endpoint: "https://other.example/v1", model: "m2")
        registry.add(first)
        registry.add(second)
        defer { registry.delete(first.id); registry.delete(second.id) }

        var updated = first
        updated.model = "new-model"
        registry.update(updated)
        XCTAssertEqual(registry.profiles.first(where: { $0.id == first.id })?.model, "new-model")
        XCTAssertEqual(registry.profiles.first(where: { $0.id == second.id })?.model, "m2")
    }

    func testMultipleMCPConfigsAreIndependent() {
        let client = WQMCPClient.shared
        let a = WQMCPServerConfig(name: "A", url: "http://127.0.0.1:9001/mcp")
        let b = WQMCPServerConfig(name: "B", url: "http://127.0.0.1:9002/mcp")
        client.add(a)
        client.add(b)
        defer { client.delete(a.id); client.delete(b.id) }

        client.setEnabled(a, false)
        XCTAssertEqual(client.configs.first(where: { $0.id == a.id })?.enabled, false)
        XCTAssertEqual(client.configs.first(where: { $0.id == b.id })?.enabled, true)
    }

    func testMCPRoutingRegistersNamespacedTools() {
        let registry = WQToolRegistry.shared
        let name = "mcp_test_echo"
        registry.register(WQToolDescriptor(name, "Echo for routing test")) { args in
            "echo: \(args["text"] ?? "")"
        }
        defer { registry.unregister(name) }
        XCTAssertTrue(registry.list().contains(where: { $0.name == name }))
        let expectation = expectation(description: "tool call")
        Task { @MainActor in
            do {
                let result = try await registry.call(name, args: ["text": "ok"])
                XCTAssertEqual(result, "echo: ok")
            } catch {
                XCTFail(error.localizedDescription)
            }
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2)
    }

    func testExternalSchemaKeepsTypes() {
        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "path": ["type": "string"],
                "count": ["type": "integer"],
                "recursive": ["type": "boolean", "default": false],
                "tags": ["type": "array", "items": ["type": "string"]],
                "mode": ["type": "string", "enum": ["fast", "slow"]],
            ],
            "required": ["path"],
        ]
        let descriptor = WQToolDescriptor("mcp_test_schema", "schema", inputSchema: schema)
        let stored = descriptor.schema as NSDictionary
        XCTAssertEqual(stored, schema as NSDictionary)
        let properties = stored["properties"] as? [String: Any]
        XCTAssertEqual((properties?["count"] as? [String: Any])?["type"] as? String, "integer")
        XCTAssertEqual(stored["required"] as? [String], ["path"])
    }

    func testProviderModelsStayIndependent() {
        let registry = WQProviderRegistry.shared
        let profile = WQProviderProfile(kind: .custom, name: "Models", endpoint: "https://models.example/v1", model: "first")
        registry.add(profile)
        defer { registry.delete(profile.id) }
        registry.addModel("second", to: profile.id)
        registry.addModel("third", to: profile.id)
        let models = registry.savedModels(for: profile)
        XCTAssertTrue(models.contains("first"))
        XCTAssertTrue(models.contains("second"))
        registry.useModel("second", for: profile.id)
        XCTAssertEqual(registry.selected?.model, "second")
        registry.removeModel("second", from: profile.id)
        XCTAssertFalse(registry.savedModels(for: profile).contains("second"))
    }

    func testSessionStoreRoundTrip() {
        let id = UUID()
        let attachment = WQAttachment(name: "note.txt", mime: "text/plain", data: Data("hello".utf8))
        let message = WQMessage(role: .you, text: "Hi", attachments: [attachment])
        let session = WQChatSession(id: id, title: "Test", created: .now, messages: [message], draft: "draft")
        WQChatStore.save([session])
        defer { WQChatStore.deleteAttachments(for: id) }
        let loaded = WQChatStore.load()
        let match = loaded.first { $0.id == id }
        XCTAssertEqual(match?.messages.first?.text, "Hi")
        XCTAssertEqual(match?.messages.first?.attachments?.first?.name, "note.txt")
        XCTAssertEqual(match?.draft, "draft")
    }

    func testInvalidTCPPortIsRejected() async {
        do {
            _ = try await WQProbe.run(name: "tcp_probe", args: ["host": "127.0.0.1", "port": 70000])
            XCTFail("Expected invalid port to throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("port"))
        }
    }

    func testToolErrorIsReported() async {
        let registry = WQToolRegistry.shared
        registry.register(WQToolDescriptor("test_failure", "fails", parameters: [:])) { _ in
            throw WQToolError.missing("path")
        }
        defer { registry.unregister("test_failure") }
        do {
            _ = try await registry.call("test_failure", args: [:])
            XCTFail("Expected error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("path"))
        }
    }
}
