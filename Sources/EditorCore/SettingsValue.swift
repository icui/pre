import CoreFoundation
import Foundation

/// Extensible JSON value representation for Pre settings.
/// Supports primitives, arrays, and nested objects so future steps (keybindings, agent profiles,
/// file excludes, task defaults) can register structured settings on the same schema and storage.
public enum SettingValue: Equatable, Hashable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([SettingValue])
    case object([String: SettingValue])
    case null

    public var boolValue: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let v):
            return v
        case .double(let v) where v.isFinite && v.rounded(.towardZero) == v && v >= Double(Int.min) && v <= Double(Int.max):
            return Int(v)
        default:
            return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let v): return v
        case .int(let v): return Double(v)
        default: return nil
        }
    }

    public var stringValue: String? {
        if case .string(let v) = self { return v }
        return nil
    }

    public var stringArrayValue: [String]? {
        guard case .array(let items) = self else { return nil }
        var strings: [String] = []
        strings.reserveCapacity(items.count)
        for item in items {
            guard case .string(let s) = item else { return nil }
            strings.append(s)
        }
        return strings
    }

    public var objectValue: [String: SettingValue]? {
        if case .object(let dict) = self { return dict }
        return nil
    }

    public var typeName: String {
        switch self {
        case .bool: return "boolean"
        case .int: return "integer"
        case .double: return "number"
        case .string: return "string"
        case .array: return "array"
        case .object: return "object"
        case .null: return "null"
        }
    }

    /// Compact human-readable formatting for UI badges and override summaries.
    public var displayString: String {
        switch self {
        case .bool(let v): return v ? "On" : "Off"
        case .int(let v): return String(v)
        case .double(let v):
            if v.rounded(.towardZero) == v {
                return String(Int(v))
            }
            return String(v)
        case .string(let v): return v.isEmpty ? "Default" : v
        case .array(let items):
            return "[\(items.map(\.displayString).joined(separator: ", "))]"
        case .object(let dict):
            return "{\(dict.count) \(dict.count == 1 ? "entry" : "entries")}"
        case .null:
            return "null"
        }
    }

    /// Converts a Foundation `JSONSerialization` value into a `SettingValue`.
    public static func fromJSONObject(_ raw: Any) -> SettingValue? {
        if raw is NSNull {
            return .null
        }
        if let string = raw as? String {
            return .string(string)
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            let objCType = String(cString: number.objCType)
            switch objCType {
            case "f", "d":
                let d = number.doubleValue
                if d.isFinite, d.rounded(.towardZero) == d,
                   d >= Double(Int.min), d <= Double(Int.max),
                   !String(describing: number).contains(".") {
                    return .int(number.intValue)
                }
                return .double(d)
            default:
                return .int(number.intValue)
            }
        }
        if let array = raw as? [Any] {
            var mapped: [SettingValue] = []
            mapped.reserveCapacity(array.count)
            for item in array {
                guard let value = fromJSONObject(item) else { return nil }
                mapped.append(value)
            }
            return .array(mapped)
        }
        if let dict = raw as? [String: Any] {
            var mapped: [String: SettingValue] = [:]
            mapped.reserveCapacity(dict.count)
            for (k, v) in dict {
                guard let value = fromJSONObject(v) else { return nil }
                mapped[k] = value
            }
            return .object(mapped)
        }
        return nil
    }

    /// Converts back to a Foundation object compatible with `JSONSerialization`.
    public func toJSONObject() -> Any {
        switch self {
        case .bool(let v): return NSNumber(value: v)
        case .int(let v): return NSNumber(value: v)
        case .double(let v): return NSNumber(value: v)
        case .string(let v): return v
        case .array(let items): return items.map { $0.toJSONObject() }
        case .object(let dict): return dict.mapValues { $0.toJSONObject() }
        case .null: return NSNull()
        }
    }
}

/// Errors produced when parsing a settings file's JSON/JSONC syntax.
public enum SettingsParseError: Error, Equatable, LocalizedError, Sendable {
    case invalidUTF8
    case malformedJSON(String)
    case expectedTopLevelObject(found: String)

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8:
            return "File is not valid UTF-8 text."
        case .malformedJSON(let detail):
            return detail
        case .expectedTopLevelObject(let found):
            return "Settings file must contain a top-level JSON object, found \(found)."
        }
    }
}

/// JSON with Comments (JSONC) utilities: strips `//` line comments, `/* ... */` block comments,
/// and trailing commas before `}` or `]` while preserving string literals and line numbers.
public enum JSONC {
    public static func stripCommentsAndTrailingCommas(_ source: String) -> String {
        let strippedComments = stripComments(source)
        return stripTrailingCommas(strippedComments)
    }

    private static func stripComments(_ source: String) -> String {
        var result = ""
        result.reserveCapacity(source.count)

        let chars = Array(source)
        let count = chars.count
        var i = 0
        var inString = false
        var escaped = false

        while i < count {
            let c = chars[i]
            if inString {
                result.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if c == "\"" {
                inString = true
                result.append(c)
                i += 1
                continue
            }

            if c == "/", i + 1 < count {
                let next = chars[i + 1]
                if next == "/" {
                    i += 2
                    while i < count && chars[i] != "\n" && chars[i] != "\r" {
                        i += 1
                    }
                    continue
                }
                if next == "*" {
                    i += 2
                    while i < count {
                        if chars[i] == "*", i + 1 < count, chars[i + 1] == "/" {
                            i += 2
                            break
                        }
                        if chars[i] == "\n" {
                            result.append("\n")
                        }
                        i += 1
                    }
                    continue
                }
            }

            result.append(c)
            i += 1
        }
        return result
    }

    private static func stripTrailingCommas(_ source: String) -> String {
        var result = ""
        result.reserveCapacity(source.count)

        let chars = Array(source)
        let count = chars.count
        var i = 0
        var inString = false
        var escaped = false

        while i < count {
            let c = chars[i]
            if inString {
                result.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if c == "\"" {
                inString = true
                result.append(c)
                i += 1
                continue
            }

            if c == "," {
                var lookahead = i + 1
                while lookahead < count && chars[lookahead].isWhitespace {
                    lookahead += 1
                }
                if lookahead < count && (chars[lookahead] == "}" || chars[lookahead] == "]") {
                    i += 1
                    continue
                }
            }

            result.append(c)
            i += 1
        }
        return result
    }

    public static func parseObject(from data: Data) throws -> [String: SettingValue] {
        guard let text = String(data: data, encoding: .utf8) else {
            throw SettingsParseError.invalidUTF8
        }
        let trimmed = stripCommentsAndTrailingCommas(text).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return [:]
        }
        let cleaned = stripCommentsAndTrailingCommas(text)
        let cleanedData = Data(cleaned.utf8)

        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: cleanedData, options: [.fragmentsAllowed])
        } catch let error as NSError {
            let detail = describeJSONError(error, in: cleaned)
            throw SettingsParseError.malformedJSON(detail)
        }

        guard let value = SettingValue.fromJSONObject(raw) else {
            throw SettingsParseError.malformedJSON("Unsupported JSON value in settings file.")
        }
        guard case .object(let dict) = value else {
            throw SettingsParseError.expectedTopLevelObject(found: value.typeName)
        }
        return dict
    }

    public static func encodeObject(_ object: [String: SettingValue]) throws -> Data {
        let jsonObject = object.mapValues { $0.toJSONObject() }
        var data = try JSONSerialization.data(
            withJSONObject: jsonObject,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        if data.last != 0x0A {
            data.append(0x0A)
        }
        return data
    }

    private static func describeJSONError(_ error: NSError, in source: String) -> String {
        let base = (error.userInfo[NSDebugDescriptionErrorKey] as? String)
            ?? error.localizedDescription
        if !base.localizedCaseInsensitiveContains("line "),
           let index = error.userInfo["NSJSONSerializationErrorIndex"] as? Int, index >= 0 {
            let (line, col) = lineAndColumn(atUTF8Offset: index, in: source)
            return "Line \(line), column \(col): \(base)"
        }
        return base
    }

    private static func lineAndColumn(atUTF8Offset offset: Int, in source: String) -> (Int, Int) {
        let utf8 = source.utf8
        var line = 1
        var col = 1
        var count = 0
        for byte in utf8 {
            if count >= offset { break }
            if byte == 0x0A {
                line += 1
                col = 1
            } else {
                col += 1
            }
            count += 1
        }
        return (line, col)
    }
}
