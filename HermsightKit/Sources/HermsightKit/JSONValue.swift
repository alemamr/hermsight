import Foundation

/// A lossless-enough JSON tree. The gateway adds fields freely, so reading leniently matters more than strict decoding.
public enum JSONValue: Sendable, Hashable, Codable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Double.self) {
            self = .number(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([JSONValue].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v):
            if v.rounded() == v, abs(v) < 9e15 { try c.encode(Int64(v)) } else { try c.encode(v) }
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public static func parse(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }
    public static func parse(_ text: String) throws -> JSONValue { try parse(Data(text.utf8)) }

    public func data(pretty: Bool = false) -> Data {
        let e = JSONEncoder()
        e.outputFormatting =
            pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data("null".utf8)
    }

    public subscript(_ key: String) -> JSONValue {
        if case .object(let o) = self { return o[key] ?? .null }
        return .null
    }
    public subscript(_ index: Int) -> JSONValue {
        if case .array(let a) = self, a.indices.contains(index) { return a[index] }
        return .null
    }

    public var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var number: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    public var int: Int? { number.flatMap { $0.isFinite && abs($0) < 9e15 ? Int($0) : nil } }
    public var bool: Bool? {
        switch self {
        case .bool(let b): b
        case .number(let n): n != 0
        default: nil
        }
    }

    public var array: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var object: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var isNull: Bool { self == .null }

    /// Text for display whatever the underlying type.
    public var display: String {
        switch self {
        case .null: ""
        case .bool(let b): b ? "Yes" : "No"
        case .number(let n): n.rounded() == n && abs(n) < 9e15 ? String(Int64(n)) : String(format: "%g", n)
        case .string(let s): s
        case .array(let a): a.map(\.display).joined(separator: ", ")
        case .object: String(decoding: data(), as: UTF8.self)
        }
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
    public init(stringLiteral v: String) { self = .string(v) }
    public init(integerLiteral v: Int) { self = .number(Double(v)) }
    public init(floatLiteral v: Double) { self = .number(v) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(arrayLiteral e: JSONValue...) { self = .array(e) }
    public init(dictionaryLiteral e: (String, JSONValue)...) { self = .object(Dictionary(e, uniquingKeysWith: { $1 })) }
    public init(nilLiteral: ()) { self = .null }
}

extension Double {
    /// Numbers arrive from files and servers; converting a huge one the plain way stops the app.
    public var clampedInt: Int { isFinite ? Int(Swift.max(-9e15, Swift.min(9e15, self))) : 0 }
}

public enum HermesDate {
    /// Hermes mixes Unix seconds and ISO 8601 (with and without fractions or a zone). Boards hold thousands of dates,
    /// so this reads the digits directly instead of building a formatter for each one.
    public static func parse(_ value: JSONValue) -> Date? {
        if let n = value.number {
            let seconds = n > 1e12 ? n / 1000 : n
            // Up to the year 9999.
            return seconds > 0 && seconds < 253_402_300_800 ? Date(timeIntervalSince1970: seconds) : nil
        }
        guard let s = value.string, s.utf8.count >= 10, s.utf8.count <= 40 else { return nil }
        let b = Array(s.trimmingCharacters(in: .whitespaces).utf8)
        func num(_ at: Int, _ n: Int) -> Int? {
            guard at + n <= b.count else { return nil }
            var v = 0
            for k in at..<(at + n) {
                guard b[k] >= 48, b[k] <= 57 else { return nil }
                v = v * 10 + Int(b[k] - 48)
            }
            return v
        }
        let dash = UInt8(ascii: "-")
        let colon = UInt8(ascii: ":")
        guard let y = num(0, 4), b.count >= 10, b[4] == dash, b[7] == dash, let mo = num(5, 2), let d = num(8, 2),
            (1...12)
                .contains(mo),
            (1...31)
                .contains(d)
        else { return nil }
        var h = 0
        var mi = 0
        var sec = 0
        var frac = 0.0
        var zone: Int?
        var i = 10
        if i < b.count {
            guard b[i] == UInt8(ascii: "T") || b[i] == UInt8(ascii: "t") || b[i] == UInt8(ascii: " "),
                let hh = num(i + 1, 2), i + 3 < b.count, b[i + 3] == colon, let mm = num(i + 4, 2)
            else { return nil }
            h = hh
            mi = mm
            i += 6
            if i < b.count, b[i] == colon {
                guard let ss = num(i + 1, 2) else { return nil }
                sec = ss
                i += 3
            }
            if i < b.count, b[i] == UInt8(ascii: ".") || b[i] == UInt8(ascii: ",") {
                i += 1
                var scale = 0.1
                var any = false
                while i < b.count, b[i] >= 48, b[i] <= 57 {
                    frac += Double(b[i] - 48) * scale
                    scale /= 10
                    i += 1
                    any = true
                }
                if !any { return nil }
            }
            if i < b.count, b[i] == UInt8(ascii: " ") { i += 1 }
            if i < b.count {
                switch b[i] {
                case UInt8(ascii: "Z"), UInt8(ascii: "z"):
                    zone = 0
                    i += 1
                case UInt8(ascii: "+"), dash:
                    let sign = b[i] == dash ? -1 : 1
                    guard let zh = num(i + 1, 2) else { return nil }
                    i += 3
                    if i < b.count, b[i] == colon { i += 1 }
                    let zm = num(i, 2) ?? 0
                    if i + 2 <= b.count { i += 2 }
                    guard zh <= 18, zm < 60 else { return nil }
                    zone = sign * (zh * 3600 + zm * 60)
                default: return nil
                }
            }
            guard i == b.count, h <= 24, mi < 60, sec <= 60 else { return nil }
        }
        if let zone {
            // Days since 1970 by the civil calendar, no calendar object needed.
            let yy = mo <= 2 ? y - 1 : y
            let era = (yy >= 0 ? yy : yy - 399) / 400
            let yoe = yy - era * 400
            let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            return Date(
                timeIntervalSince1970: Double(
                    (era * 146_097 + doe - 719_468) * 86_400 + h * 3600 + mi * 60 + sec - zone) + frac)
        }
        var cal = local
        cal.timeZone = .current
        return cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: sec))?
            .addingTimeInterval(frac)
    }
    private static let local = Calendar(identifier: .gregorian)

    /// A day with no time, like "2026-12-21". It is a whole day, not midnight, so it must never be shown with a time.
    public static func isDateOnly(_ value: JSONValue) -> Bool {
        guard let s = value.string?.trimmingCharacters(in: .whitespaces), s.utf8.count == 10 else { return false }
        return parse(.string(s)) != nil
    }

    /// How a date reads on a card: with its time, or for a whole day, the day alone.
    public static func label(_ date: Date, allDay: Bool) -> String {
        date.formatted(date: .abbreviated, time: allDay ? .omitted : .shortened)
    }
}
