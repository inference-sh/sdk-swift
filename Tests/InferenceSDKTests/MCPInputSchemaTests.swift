import XCTest
@testable import InferenceSDK

/// Multi-select and choice descriptions in an elicitation's requestedSchema
/// (js sdk-js/src/agent/mcp-input.test.ts).
final class MCPInputSchemaTests: XCTestCase {
    private func properties(_ properties: JSONValue) throws -> [String: ElicitPropertySchema] {
        let request = InputRequest(method: "elicitation/create",
                                   params: ["message": "m", "requestedSchema": ["type": "object", "properties": properties]])
        return try XCTUnwrap(request.elicitParams?.requestedSchema?.properties)
    }

    func testMultiSelectAndDescriptions() throws {
        let props = try properties([
            "tags": ["type": "array", "items": ["type": "string", "anyOf": [["const": "a", "title": "A", "description": "first"]]],
                     "minItems": 1, "maxItems": 2],
            "plain": ["type": "array", "items": ["enum": ["x", "y"]]],
            "color": ["type": "string", "oneOf": [["const": "r", "title": "Red", "description": "warm"]]],
        ])
        let tags = try XCTUnwrap(props["tags"])
        XCTAssertEqual(tags.items?.type, "string")
        XCTAssertEqual(tags.items?.anyOf, [.init(const: "a", title: "A", description: "first")])
        XCTAssertEqual(tags.minItems, 1)
        XCTAssertEqual(tags.maxItems, 2)
        XCTAssertEqual(props["plain"]?.items?.enum, ["x", "y"])
        XCTAssertEqual(props["color"]?.oneOf?.first?.description, "warm")
    }

    /// js "drops malformed choices of a property".
    func testMalformedItemsAreDropped() throws {
        let props = try properties([
            "c": ["type": "array", "items": "string"],
            "d": ["type": "array", "items": ["enum": 5, "anyOf": [.null, ["const": "k"]]]],
            "e": ["type": "array", "minItems": "1", "items": ["enum": ["x", 2]]],
            "f": ["type": "string", "oneOf": [["const": "r", "title": 3]]],
        ])
        XCTAssertNil(props["c"]?.items)
        XCTAssertEqual(props["c"]?.type, "array")
        XCTAssertNil(props["d"]?.items?.enum)
        XCTAssertEqual(props["d"]?.items?.anyOf, [.init(const: "k")])
        XCTAssertNil(props["e"]?.minItems)
        XCTAssertEqual(props["e"]?.items?.enum, ["x"])
        // A stray title type keeps the choice, without the title.
        XCTAssertEqual(props["f"]?.oneOf, [.init(const: "r")])
    }
}
