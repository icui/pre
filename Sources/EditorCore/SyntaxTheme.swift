import Foundation

public struct SyntaxTheme: Decodable, Sendable {
    public enum Color: Equatable, Sendable, Decodable {
        case rgb(UInt32)
        case system(String)

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if value.count == 7, value.first == "#", value.dropFirst().allSatisfy({ $0.isHexDigit }),
               let rgb = UInt32(value.dropFirst(), radix: 16) {
                self = .rgb(rgb)
            } else if ["secondaryLabel", "text", "red", "purple", "blue", "teal", "orange", "green"].contains(value) {
                self = .system(value)
            } else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown syntax color \(value)")
            }
        }
    }

    private struct Pair: Decodable, Sendable {
        let light: Color
        let dark: Color
        enum CodingKeys: CodingKey { case light, dark }
        init(from decoder: Decoder) throws {
            if let pair = try? decoder.container(keyedBy: CodingKeys.self) {
                light = try pair.decode(Color.self, forKey: .light)
                dark = try pair.decode(Color.self, forKey: .dark)
            } else {
                light = try Color(from: decoder)
                dark = light
            }
        }
    }

    private let colors: [SyntaxKind: Pair]
    private enum CodingKeys: CodingKey { case colors }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try container.decode([String: Pair].self, forKey: .colors)
        var mapped: [SyntaxKind: Pair] = [:]
        for (name, pair) in entries {
            guard let kind = SyntaxKind(rawValue: name) else {
                throw DecodingError.dataCorruptedError(forKey: .colors, in: container, debugDescription: "Unknown syntax kind \(name)")
            }
            mapped[kind] = pair
        }
        colors = mapped
    }

    public func color(for kind: SyntaxKind, dark: Bool) -> Color? {
        guard let pair = kind.resolve(in: colors) else { return nil }
        return dark ? pair.dark : pair.light
    }
}

public struct SyntaxFiles<Value: Decodable> {
    public var files: [(url: URL, value: Value)] = []
    public var problems: [String] = []

    public init(in directories: [URL]) {
        for directory in directories {
            do {
                let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                        options: .skipsHiddenFiles)
                for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension.lowercased() == "json" {
                    do {
                        let value = try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
                        files.append((url, value))
                    } catch let error as DecodingError {
                        problems.append("\(url.path): \(Self.describe(error))")
                    } catch {
                        problems.append("\(url.path): \(error.localizedDescription)")
                    }
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            } catch {
                problems.append("\(directory.path): \(error.localizedDescription)")
            }
        }
    }
    private static func describe(_ error: DecodingError) -> String {
        let context: DecodingError.Context
        switch error {
        case .dataCorrupted(let value), .typeMismatch(_, let value), .keyNotFound(_, let value),
             .valueNotFound(_, let value): context = value
        @unknown default: return error.localizedDescription
        }
        let field = context.codingPath.map(\.stringValue).joined(separator: ".")
        let detail = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            ?? context.debugDescription
        return field.isEmpty ? detail : "\(field): \(detail)"
    }

}
