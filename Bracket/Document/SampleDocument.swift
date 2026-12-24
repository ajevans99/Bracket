import BracketCore
import Foundation

/// A small order and its schema, for trying Bracket without a file. The order has mistakes for the
/// schema to find.
nonisolated enum SampleDocument {
    static let order = """
        {
          "id": "ord_2042",
          "placed": "2026-03-14T09:26:53Z",
          "status": "shiped",
          "customer": {
            "name": "Ava Moreau",
            "email": "ava.moreau",
            "address": {
              "street": "18 Harbour Lane",
              "city": "Halifax",
              "country": "CA"
            }
          },
          "items": [
            { "sku": "LAMP-01", "name": "Brass desk lamp", "quantity": 1, "price": 89.0 },
            { "sku": "BULB-60", "name": "Warm bulb", "quantity": 0, "price": 6.5 },
            { "sku": "CORD-2M", "quantity": 2, "price": 12.25 }
          ],
          "gift": true,
          "note": null,
          "total": 120.0
        }

        """

    static let orderSchema = """
        {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          "$id": "https://example.com/order.schema.json",
          "title": "Order",
          "description": "An order placed in the shop.",
          "type": "object",
          "required": ["id", "placed", "status", "customer", "items", "total"],
          "properties": {
            "id": {
              "description": "Identifies the order. Never reused.",
              "type": "string",
              "pattern": "^ord_[0-9]+$"
            },
            "placed": { "description": "When the customer placed the order.", "type": "string", "format": "date-time" },
            "status": {
              "description": "How far along the order is.",
              "enum": ["placed", "packed", "shipped", "delivered"],
              "default": "placed"
            },
            "customer": { "$ref": "#/$defs/Customer" },
            "items": {
              "description": "What was ordered, in the order it was added.",
              "type": "array",
              "items": { "$ref": "#/$defs/Item" },
              "minItems": 1
            },
            "gift": { "description": "Whether to leave out the receipt.", "type": "boolean", "default": false },
            "note": { "description": "A message for the packer.", "type": ["string", "null"], "maxLength": 200 },
            "total": { "description": "The total in the shop’s currency.", "type": "number", "minimum": 0 }
          },
          "additionalProperties": false,
          "$defs": {
            "Customer": {
              "title": "Customer",
              "type": "object",
              "required": ["name", "email"],
              "properties": {
                "name": { "type": "string", "minLength": 1 },
                "email": { "description": "Where receipts are sent.", "type": "string", "format": "email" },
                "address": { "$ref": "#/$defs/Address" }
              }
            },
            "Address": {
              "title": "Address",
              "type": "object",
              "required": ["street", "city", "country"],
              "properties": {
                "street": { "type": "string" },
                "city": { "type": "string" },
                "country": { "description": "A two-letter ISO 3166 code.", "type": "string", "pattern": "^[A-Z]{2}$" }
              }
            },
            "Item": {
              "title": "Item",
              "type": "object",
              "required": ["sku", "name", "quantity", "price"],
              "properties": {
                "sku": { "description": "The code on the shelf.", "type": "string" },
                "name": { "type": "string" },
                "quantity": { "type": "integer", "minimum": 1 },
                "price": { "description": "For one, before tax.", "type": "number", "minimum": 0 }
              }
            }
          }
        }

        """

    /// Whether a document began as the sample order, so its schema still applies once it's edited.
    static func isOrder(_ source: SourceText) -> Bool {
        source.count < 4_000 && source.string.hasPrefix(order.prefix(while: { $0 != "," }))
    }

    static let orderName = "Order.json"
    static let schemaName = "Order.schema.json"

    /// Writes both files into `directory`, unless they're there, and returns the order's URL.
    static func make(in directory: URL) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, text) in [(schemaName, orderSchema), (orderName, order)] {
            let url = directory.appending(path: name)
            guard !manager.fileExists(atPath: url.path(percentEncoded: false)) else { continue }
            // A coordinated write tells the document browser and Finder that the file appeared.
            var coordinationError: NSError?
            var writeError: (any Error)?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
                do { try Data(text.utf8).write(to: url) } catch { writeError = error }
            }
            if let error = coordinationError ?? writeError { throw error }
        }
        return directory.appending(path: orderName)
    }

    #if os(visionOS)
    /// Puts the samples in Bracket's folder the first time it launches. Apple Vision Pro shows the
    /// document browser without the launch screen, so there's no button for them.
    static func addOnFirstLaunch() {
        let key = "AddedSample"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        Task.detached(priority: .utility) {
            guard (try? make(in: .documentsDirectory)) != nil else { return }
            UserDefaults.standard.set(true, forKey: key)
        }
    }
    #endif
}
