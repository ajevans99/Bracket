import Foundation
import Testing

@testable import BracketCore

/// The same numbers every run, so a failure can be repeated.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        return FNV.mix(state)
    }
}

func tree(_ json: String) throws -> JSONTree { try JSONTree.parse(json) }

func schema(_ json: String) throws -> SchemaDocument { SchemaDocument(tree: try JSONTree.parse(json)) }

func validate(_ json: String, with schemaText: String, checksFormats: Bool = true) async throws -> [Problem] {
    let validator = try await SchemaValidator(document: schema(schemaText), checksFormats: checksFormats)
    return try await validator.validate(tree(json)).problems
}

extension JSONTree {
    func applying(_ edit: TextEdit?) throws -> String {
        source.replacing(try #require(edit).range, with: edit?.replacement ?? "").string
    }
}
