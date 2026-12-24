import Foundation

/// The values whose key or value contains some text, ignoring case.
public struct SearchResults: Sendable {
    /// Matching values in document order, at most ``JSONTree/searchLimit``.
    public var nodes: [JSONTree.Node]
    /// How many match in all.
    public var total: Int
}

extension JSONTree {
    public static let searchLimit = 20_000

    /// Finds `text` in keys and in strings, numbers, booleans and nulls as they're shown.
    public func search(_ text: String) throws -> SearchResults {
        var results = SearchResults(nodes: [], total: 0)
        let needle = Array(text.lowercased().utf8)
        guard !needle.isEmpty else { return results }
        let isASCII = needle.allSatisfy { $0 < 0x80 }

        func matches(_ range: Range<Int>, _ hasEscapes: Bool, _ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            if isASCII, !hasEscapes { return Self.contains(needle, in: UnsafeBufferPointer(rebasing: bytes[range])) }
            let value = hasEscapes ? JSONText.unescaped(source.bytes[range]) : source.string(in: range)
            return value.range(of: text, options: .caseInsensitive) != nil
        }

        try source.bytes.withUnsafeBufferPointer { bytes in
            for node in records.indices {
                if node & 0xFFFF == 0 { try Task.checkCancellation() }
                let record = records[node]
                var isMatch = false
                if record.keyStart != Record.none, let key = keyRange(node) {
                    isMatch = matches(key.lowerBound + 1..<key.upperBound - 1, record.keyHasEscapes, bytes)
                }
                if !isMatch, !record.kind.isContainer {
                    let quote = record.kind == .string ? 1 : 0
                    isMatch = matches(Int(record.start) + quote..<Int(record.end) - quote, record.hasEscapes, bytes)
                }
                if isMatch {
                    results.total += 1
                    if results.nodes.count < Self.searchLimit { results.nodes.append(node) }
                }
            }
        }
        return results
    }

    /// Whether `bytes` contain `needle`, which is lowercase ASCII, ignoring ASCII case.
    private static func contains(_ needle: [UInt8], in bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard bytes.count >= needle.count else { return false }
        @inline(__always) func lowercase(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte }
        let first = needle[0]
        for start in 0...(bytes.count - needle.count) where lowercase(bytes[start]) == first {
            var offset = 1
            while offset < needle.count, lowercase(bytes[start + offset]) == needle[offset] { offset += 1 }
            if offset == needle.count { return true }
        }
        return false
    }
}
