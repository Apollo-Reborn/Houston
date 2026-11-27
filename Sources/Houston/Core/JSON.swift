// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A JSON object as `JSONSerialization` reads and writes it.
typealias JSONObject = [String: Any]

/// Typed reads from `JSONSerialization` output.
///
/// `JSONSerialization` gives booleans as `NSNumber`, and Swift's `as? Bool`
/// also accepts the numbers 0 and 1 (and `as? Int` accepts `true`), so these
/// helpers check the number's real type.
enum JSON {
    static func isNull(_ value: Any?) -> Bool {
        value == nil || value is NSNull
    }

    static func object(_ value: Any?) -> JSONObject? {
        value as? JSONObject
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    static func string(_ value: Any?) -> String? {
        value as? String
    }

    static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, isBoolean(number) else { return nil }
        return number.boolValue
    }

    /// A number that isn't a boolean.
    static func number(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, !isBoolean(number) else { return nil }
        return number
    }

    static func int(_ value: Any?) -> Int? {
        number(value)?.intValue
    }

    static func double(_ value: Any?) -> Double? {
        number(value)?.doubleValue
    }

    /// Follows a path of object keys, e.g. `path(node, "subreddit", "name")`.
    static func path(_ value: Any?, _ keys: String...) -> Any? {
        var current = value
        for key in keys {
            guard let object = current as? JSONObject else { return nil }
            current = object[key]
        }
        return current
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// Parses a JSON document. Returns nil for anything that isn't JSON.
    static func parse(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// Serialises a JSON value with sorted keys, so equal input gives equal bytes.
    static func encode(_ value: Any) -> Data {
        // Only called with values built from JSON-safe types; a failure here is
        // a programming error.
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        else {
            preconditionFailure("Houston built a value that isn't valid JSON")
        }
        return data
    }

    /// `value`, or `NSNull()` when it's nil, for building output objects.
    static func orNull(_ value: Any?) -> Any {
        value ?? NSNull()
    }
}
