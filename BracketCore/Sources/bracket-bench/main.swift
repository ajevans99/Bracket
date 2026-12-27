import BracketCore
import Foundation

// Times the engine on a generated document, or a file.
//
//   swift run -c release bracket-bench 100          # 100 MB of generated orders
//   swift run -c release bracket-bench file.json
//   swift run -c release bracket-bench 100 --write big.json

let arguments = Array(CommandLine.arguments.dropFirst())
let source: SourceText
if let megabytes = arguments.first.flatMap(Int.init) {
    var text = "{\"orders\": [\n"
    text.reserveCapacity(megabytes * 1_000_000 + 1_000)
    var index = 0
    while text.utf8.count < megabytes * 1_000_000 {
        if index > 0 { text += ",\n" }
        text += """
              {"id": \(index), "customer": {"name": "Customer \(index % 977)", "email": "c\(index % 977)@example.com"}, "placed": "2026-01-02T03:04:05Z", \
            "total": \(Double(index % 10_000) / 100), "paid": \(index % 3 == 0), "note": null, "tags": ["a", "b"]}
            """
        index += 1
    }
    source = SourceText(text + "\n]}\n")
} else if let path = arguments.first, let data = FileManager.default.contents(atPath: path), let decoded = FileEncoding.decode(data) {
    source = decoded.text
} else {
    print("usage: bracket-bench <megabytes | file.json> [--write path]")
    exit(2)
}
if let flag = arguments.firstIndex(of: "--write"), flag + 1 < arguments.count {
    try Data(source.bytes).write(to: URL(filePath: arguments[flag + 1]))
    exit(0)
}

func megabytes(_ bytes: Int) -> String { (Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(0))) + " MB" }

func memory() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return Int(info.phys_footprint)
}

func time<Value>(_ name: String, _ work: () async throws -> Value) async rethrows -> Value {
    let start = ContinuousClock.now
    let value = try await work()
    let milliseconds = (ContinuousClock.now - start) / .milliseconds(1)
    print(
        name.padding(toLength: 22, withPad: " ", startingAt: 0), milliseconds.formatted(.number.precision(.fractionLength(1))), "ms ·", megabytes(memory()),
        "in use")
    return value
}

print(megabytes(source.count))
let tree = try await time("Parse") { try JSONTree.parse(source) }
print("\(tree.count.formatted()) values")
var rows = await time("First rows") { TreeRows(tree: tree) }
_ = await time("Expand all") { rows.expandAll() }
_ = try await time("Search") { try tree.search("customer 97").total }
_ = try await time("Places") { try tree.places().count }
_ = try await time("Summarize") { try DocumentSummary(tree).places.count }
let formatted = try await time("Format") { try JSONFormatter(style: .pretty(.twoSpaces)).format(tree) }
_ = try await time("Compare with itself") { try JSONComparison(before: tree, after: tree).isIdentical }
let draft = try await time("Draft a schema") { try SchemaDraft().make(from: tree) }
let schema = SchemaDocument(tree: try JSONTree.parse(draft))
// A new key in the last order, with everything before it to read.
let last = tree.end(JSONTree.root) - 1
let place = tree.range(tree.parent(tree.parent(last) ?? last) ?? last).upperBound - 1
let typing = source.replacing(place..<place, with: ", \"")
_ = await time("Suggest a key") { schema.suggestions(in: typing, at: place + 3)?.items.count }
_ = try await time("Notes from the schema") { try SchemaNotes(tree, schema: schema).nodes.count }
_ = try await time("Keys that aren't set") { try UnsetKeys(tree, schema: schema).count }
let validator = try await time("Prepare the schema") { try await SchemaValidator(document: schema, checksFormats: true) }
let report = try await time("Validate") { try await validator.validate(tree) }
print(report.total, "problems")
let relaxed = try await SchemaValidator(document: schema, checksFormats: false)
_ = try await time("Without formats") { try await relaxed.validate(tree) }

// Every order fits the second of two choices, and each has text with JSON inside.
let choosing = SchemaDocument(
    tree: try JSONTree.parse(
        ##"""
        {"properties": {"orders": {"items": {"oneOf": [
          {"title": "Refund", "properties": {"total": {"exclusiveMaximum": 0}}},
          {"title": "Order", "properties": {"total": {"minimum": 0}, "paid": {"anyOf": [{"const": true}, {"const": false, "deprecated": true}]},
            "customer": {"properties": {"name": {"contentMediaType": "text/plain"}}}}}]}}}}
        """##))
let chooser = try await SchemaValidator(document: choosing, checksFormats: true)
let chosen = try await time("Validate choices") { try await chooser.validate(tree) }
print(chosen.total, "problems")
let notes = try await time("Notes with choices") { try SchemaNotes(tree, schema: choosing, choices: chosen.choices) }
_ = try await time("Check content") { try await choosing.contentProblems(in: tree, notes.contents, checksFormats: true).count }
_ = try await time("List annotations") { try await chooser.validate(tree, listsAnnotations: true).annotations.count }
