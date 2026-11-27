// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Parses GraphQL's ISO 8601 timestamps, e.g. `2026-11-24T04:47:09.150000+0000`.
///
/// `ISO8601DateFormatter` doesn't accept six fractional digits, so this parses
/// the fixed layout by hand: date, `T`, time, an optional fraction of any
/// length, and `Z`, `±HHMM` or `±HH:MM`.
enum Timestamp {
    /// Epoch seconds, with the fraction kept.
    static func epochSeconds(_ text: String) -> Double? {
        let chars = Array(text.utf8)
        var index = 0

        func digits(_ count: Int) -> Int? {
            guard index + count <= chars.count else { return nil }
            var value = 0
            for _ in 0..<count {
                let c = chars[index]
                guard c >= 48, c <= 57 else { return nil }
                value = value * 10 + Int(c - 48)
                index += 1
            }
            return value
        }
        func expect(_ byte: UInt8) -> Bool {
            guard index < chars.count, chars[index] == byte else { return false }
            index += 1
            return true
        }

        guard let year = digits(4), expect(45), let month = digits(2), expect(45), let day = digits(2),
              expect(84), let hour = digits(2), expect(58), let minute = digits(2), expect(58),
              let second = digits(2)
        else { return nil }
        guard (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61
        else { return nil }

        var fraction = 0.0
        if index < chars.count, chars[index] == 46 {  // "."
            index += 1
            var scale = 0.1
            var any = false
            while index < chars.count, chars[index] >= 48, chars[index] <= 57 {
                fraction += Double(chars[index] - 48) * scale
                scale /= 10
                index += 1
                any = true
            }
            guard any else { return nil }
        }

        var offset = 0
        guard index < chars.count else { return nil }
        if chars[index] == 90 {  // "Z"
            index += 1
        } else if chars[index] == 43 || chars[index] == 45 {  // "+" or "-"
            let sign = chars[index] == 45 ? -1 : 1
            index += 1
            guard let offsetHours = digits(2) else { return nil }
            _ = expect(58)
            guard let offsetMinutes = digits(2) else { return nil }
            offset = sign * (offsetHours * 3600 + offsetMinutes * 60)
        } else {
            return nil
        }
        guard index == chars.count else { return nil }

        let days = daysFromCivil(year: year, month: month, day: day)
        let seconds = days * 86400 + hour * 3600 + minute * 60 + second - offset
        return Double(seconds) + fraction
    }

    /// Whole epoch seconds, as legacy's `created_utc` and `edited` (they drop the fraction).
    static func legacySeconds(_ text: String) -> Double? {
        epochSeconds(text).map { $0.rounded(.down) }
    }

    /// Epoch milliseconds, as legacy's `voting_end_timestamp`.
    static func milliseconds(_ text: String) -> Int64? {
        epochSeconds(text).map { Int64(($0 * 1000).rounded()) }
    }

    /// Days since 1970-01-01 in the proleptic Gregorian calendar.
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }
}
