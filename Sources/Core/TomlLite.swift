import Foundation

/// A value in a TOML document.
enum TomlValue: Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([TomlValue])
    case table([String: TomlValue])

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int(value)
        case .string(let value): return Int(value)
        default: return nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var arrayValue: [TomlValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var tableValue: [String: TomlValue]? {
        if case .table(let value) = self { return value }
        return nil
    }

    var stringArrayValue: [String]? {
        arrayValue?.compactMap { $0.stringValue }
    }
}

/// A parsed TOML document with dotted-path lookups, e.g. `doc.string("webServer.port")`.
struct TomlDocument {
    var root: [String: TomlValue]

    func get(_ path: String) -> TomlValue? {
        var current: TomlValue? = .table(root)
        for component in path.split(separator: ".") {
            guard let table = current?.tableValue, let next = table[String(component)] else { return nil }
            current = next
        }
        return current
    }

    func string(_ path: String) -> String? { get(path)?.stringValue }
    func int(_ path: String) -> Int? { get(path)?.intValue }
    func bool(_ path: String) -> Bool? { get(path)?.boolValue }
    func stringArray(_ path: String) -> [String]? { get(path)?.stringArrayValue }

    func tables(_ path: String) -> [[String: TomlValue]] {
        get(path)?.arrayValue?.compactMap { $0.tableValue } ?? []
    }

    static func parse(_ text: String) throws -> TomlDocument {
        try TomlParser(text: text).parse()
    }
}

struct TomlError: Error, LocalizedError {
    let line: Int
    let message: String

    var errorDescription: String? { "TOML 第 \(line) 行：\(message)" }
}

/// Minimal TOML reader covering what frpc configuration files use:
/// tables, arrays of tables, dotted keys, basic/literal strings, numbers,
/// booleans, inline tables and multi-line arrays. Malformed lines are skipped
/// and recorded as warnings instead of failing the whole parse.
final class TomlParser {
    private final class Node {
        enum Kind { case table, arrayOfTables }

        let kind: Kind
        var scalars: [String: TomlValue] = [:]
        var children: [String: Node] = [:]
        var items: [Node] = []

        init(kind: Kind) { self.kind = kind }

        func toValue() -> TomlValue {
            switch kind {
            case .arrayOfTables:
                return .array(items.map { $0.toValue() })
            case .table:
                var result = scalars
                for (key, child) in children { result[key] = child.toValue() }
                return .table(result)
            }
        }

        func childTable(_ key: String) -> Node {
            if let existing = children[key] { return existing }
            let node = Node(kind: .table)
            children[key] = node
            return node
        }

        func childArray(_ key: String) -> Node {
            if let existing = children[key], existing.kind == .arrayOfTables { return existing }
            let node = Node(kind: .arrayOfTables)
            children[key] = node
            return node
        }

        func node(at keys: [String], lastKind: Kind) -> Node {
            var node = self
            for key in keys.dropLast() { node = node.childTable(key) }
            guard let last = keys.last else { return node }
            switch lastKind {
            case .arrayOfTables: return node.childArray(last)
            case .table: return node.childTable(last)
            }
        }
    }

    private let text: String
    private(set) var warnings: [String] = []

    init(text: String) { self.text = text }

    func parse() throws -> TomlDocument {
        let root = Node(kind: .table)
        var current = root
        for (index, rawLine) in logicalLines().enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let lineNumber = index + 1
            do {
                if line.hasPrefix("[[") {
                    guard let range = line.range(of: "]]", options: .backwards) else {
                        throw TomlError(line: lineNumber, message: "数组表头缺少 ]]")
                    }
                    let header = String(line[line.index(line.startIndex, offsetBy: 2)..<range.lowerBound])
                    let keys = try parseKeyList(header, line: lineNumber)
                    let arrayNode = root.node(at: keys, lastKind: .arrayOfTables)
                    let item = Node(kind: .table)
                    arrayNode.items.append(item)
                    current = item
                } else if line.hasPrefix("[") {
                    guard line.hasSuffix("]") else { throw TomlError(line: lineNumber, message: "表头缺少 ]") }
                    let header = String(line.dropFirst().dropLast())
                    let keys = try parseKeyList(header, line: lineNumber)
                    current = root.node(at: keys, lastKind: .table)
                } else {
                    try parseAssignment(line, into: current, line: lineNumber)
                }
            } catch let error as TomlError {
                warnings.append(error.localizedDescription)
            }
        }
        return TomlDocument(root: root.toValue().tableValue ?? [:])
    }

    // MARK: - Lines

    /// Splits the text into logical lines: comments are removed, and lines
    /// inside multi-line arrays or strings are joined together.
    private func logicalLines() -> [String] {
        let chars = Array(text)
        var lines: [String] = []
        var current = ""
        var depth = 0
        var inBasic = false
        var inLiteral = false
        var inMultiline = false
        var multilineQuote: Character = "\""
        var escape = false
        var index = 0

        func isTriple(_ quote: Character) -> Bool {
            index + 2 < chars.count && chars[index + 1] == quote && chars[index + 2] == quote
        }

        while index < chars.count {
            let char = chars[index]

            if char == "\n" {
                if inMultiline {
                    current.append(" ")
                } else if depth > 0 {
                    current.append(" ")
                } else {
                    lines.append(current)
                    current = ""
                }
                index += 1
                continue
            }
            if char == "\r" {
                index += 1
                continue
            }

            if inMultiline {
                if char == multilineQuote && isTriple(multilineQuote) {
                    inMultiline = false
                    current.append(String(repeating: String(multilineQuote), count: 3))
                    index += 3
                    continue
                }
                current.append(char)
                index += 1
                continue
            }
            if inBasic {
                if escape {
                    escape = false
                } else if char == "\\" {
                    escape = true
                } else if char == "\"" {
                    inBasic = false
                }
                current.append(char)
                index += 1
                continue
            }
            if inLiteral {
                if char == "'" { inLiteral = false }
                current.append(char)
                index += 1
                continue
            }

            switch char {
            case "#":
                while index < chars.count && chars[index] != "\n" { index += 1 }
            case "\"", "'":
                if isTriple(char) {
                    inMultiline = true
                    multilineQuote = char
                    current.append(String(repeating: String(char), count: 3))
                    index += 3
                } else {
                    if char == "\"" { inBasic = true } else { inLiteral = true }
                    current.append(char)
                    index += 1
                }
            case "[", "{":
                depth += 1
                current.append(char)
                index += 1
            case "]", "}":
                depth = max(0, depth - 1)
                current.append(char)
                index += 1
            default:
                current.append(char)
                index += 1
            }
        }

        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append(current)
        }
        return lines
    }

    // MARK: - Keys and assignments

    private func parseKeyList(_ text: String, line: Int) throws -> [String] {
        var keys: [String] = []
        var current = ""
        var quote: Character?

        for char in text {
            if let activeQuote = quote {
                if char == activeQuote {
                    quote = nil
                    keys.append(current)
                    current = ""
                    continue
                }
                current.append(char)
                continue
            }
            if char == "\"" || char == "'" {
                quote = char
                continue
            }
            if char == "." {
                let key = current.trimmingCharacters(in: .whitespaces)
                if !key.isEmpty { keys.append(key) }
                current = ""
                continue
            }
            current.append(char)
        }

        let key = current.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty { keys.append(key) }
        guard !keys.isEmpty else { throw TomlError(line: line, message: "空的表头") }
        return keys
    }

    private func parseAssignment(_ line: String, into node: Node, line number: Int) throws {
        guard let equals = Self.firstUnquotedEquals(line) else {
            throw TomlError(line: number, message: "缺少 =")
        }
        let keyPart = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
        let valuePart = String(line[line.index(after: equals)...])
        let keys = try parseKeyList(keyPart, line: number)
        var parser = ValueParser(valuePart, line: number)
        let value = try parser.parse()

        var target = node
        for key in keys.dropLast() { target = target.childTable(key) }
        target.scalars[keys.last ?? ""] = value
    }

    private static func firstUnquotedEquals(_ line: String) -> String.Index? {
        var inBasic = false
        var inLiteral = false
        var escape = false
        var index = line.startIndex

        while index < line.endIndex {
            let char = line[index]
            if inBasic {
                if escape {
                    escape = false
                } else if char == "\\" {
                    escape = true
                } else if char == "\"" {
                    inBasic = false
                }
            } else if inLiteral {
                if char == "'" { inLiteral = false }
            } else if char == "\"" {
                inBasic = true
            } else if char == "'" {
                inLiteral = true
            } else if char == "=" {
                return index
            }
            index = line.index(after: index)
        }
        return nil
    }

    // MARK: - Values

    private struct ValueParser {
        private let chars: [Character]
        private var position = 0
        private let line: Int

        init(_ text: String, line: Int) {
            self.chars = Array(text)
            self.line = line
        }

        mutating func parse() throws -> TomlValue {
            skipWhitespace()
            guard position < chars.count else { throw TomlError(line: line, message: "缺少值") }
            let value = try parseValue()
            skipWhitespace()
            guard position >= chars.count else {
                throw TomlError(line: line, message: "值后面有多余内容：\(String(chars[position...]))")
            }
            return value
        }

        private var current: Character? { position < chars.count ? chars[position] : nil }

        private mutating func skipWhitespace() {
            while let char = current, char.isWhitespace { position += 1 }
        }

        private mutating func matchesWord(_ word: String) -> Bool {
            let letters = Array(word)
            guard position + letters.count <= chars.count else { return false }
            for (offset, letter) in letters.enumerated() where chars[position + offset] != letter { return false }
            let next = position + letters.count < chars.count ? chars[position + letters.count] : " "
            if next.isLetter || next.isNumber || next == "_" { return false }
            position += letters.count
            return true
        }

        private mutating func parseValue() throws -> TomlValue {
            skipWhitespace()
            guard let char = current else { throw TomlError(line: line, message: "缺少值") }
            switch char {
            case "\"":
                return .string(try parseBasicString())
            case "'":
                return .string(try parseLiteralString())
            case "[":
                return try parseArray()
            case "{":
                return try parseInlineTable()
            default:
                if matchesWord("true") { return .bool(true) }
                if matchesWord("false") { return .bool(false) }
                return parseScalar()
            }
        }

        private mutating func parseBasicString() throws -> String {
            if position + 2 < chars.count, chars[position + 1] == "\"", chars[position + 2] == "\"" {
                position += 3
                var result = ""
                while position < chars.count {
                    if position + 2 < chars.count, chars[position] == "\"", chars[position + 1] == "\"", chars[position + 2] == "\"" {
                        position += 3
                        return result
                    }
                    result.append(chars[position])
                    position += 1
                }
                throw TomlError(line: line, message: "多行字符串未结束")
            }

            position += 1
            var result = ""
            while position < chars.count {
                let char = chars[position]
                position += 1
                if char == "\"" { return result }
                if char == "\\" {
                    guard position < chars.count else { break }
                    let escape = chars[position]
                    position += 1
                    switch escape {
                    case "n": result.append("\n")
                    case "t": result.append("\t")
                    case "r": result.append("\r")
                    case "b": result.append("\u{08}")
                    case "f": result.append("\u{0C}")
                    case "\"": result.append("\"")
                    case "\\": result.append("\\")
                    case "\n":
                        while let next = current, next.isWhitespace { position += 1 }
                    case "u", "U":
                        let length = escape == "u" ? 4 : 8
                        guard position + length <= chars.count,
                              let code = UInt32(String(chars[position..<(position + length)]), radix: 16),
                              let scalar = Unicode.Scalar(code) else {
                            throw TomlError(line: line, message: "非法的转义序列")
                        }
                        result.append(Character(scalar))
                        position += length
                    default:
                        result.append(escape)
                    }
                    continue
                }
                result.append(char)
            }
            throw TomlError(line: line, message: "字符串未结束")
        }

        private mutating func parseLiteralString() throws -> String {
            if position + 2 < chars.count, chars[position + 1] == "'", chars[position + 2] == "'" {
                position += 3
                var result = ""
                while position < chars.count {
                    if position + 2 < chars.count, chars[position] == "'", chars[position + 1] == "'", chars[position + 2] == "'" {
                        position += 3
                        return result
                    }
                    result.append(chars[position])
                    position += 1
                }
                throw TomlError(line: line, message: "多行字符串未结束")
            }

            position += 1
            var result = ""
            while position < chars.count {
                let char = chars[position]
                position += 1
                if char == "'" { return result }
                result.append(char)
            }
            throw TomlError(line: line, message: "字符串未结束")
        }

        private mutating func parseArray() throws -> TomlValue {
            position += 1
            var items: [TomlValue] = []
            while true {
                skipWhitespace()
                guard let char = current else { throw TomlError(line: line, message: "数组未结束") }
                if char == "]" {
                    position += 1
                    return .array(items)
                }
                items.append(try parseValue())
                skipWhitespace()
                guard let next = current else { throw TomlError(line: line, message: "数组未结束") }
                if next == "," {
                    position += 1
                    continue
                }
                if next == "]" {
                    position += 1
                    return .array(items)
                }
                throw TomlError(line: line, message: "数组元素之间缺少逗号")
            }
        }

        private mutating func parseInlineTable() throws -> TomlValue {
            position += 1
            var table: [String: TomlValue] = [:]
            while true {
                skipWhitespace()
                guard let char = current else { throw TomlError(line: line, message: "内联表未结束") }
                if char == "}" {
                    position += 1
                    return .table(table)
                }
                var key = ""
                while let next = current, next != "=", next != "}", !next.isWhitespace {
                    key.append(next)
                    position += 1
                }
                skipWhitespace()
                guard current == "=" else { throw TomlError(line: line, message: "内联表缺少 =") }
                position += 1
                table[key] = try parseValue()
                skipWhitespace()
                if current == "," {
                    position += 1
                    continue
                }
                if current == "}" {
                    position += 1
                    return .table(table)
                }
                throw TomlError(line: line, message: "内联表缺少逗号或 }")
            }
        }

        private mutating func parseScalar() -> TomlValue {
            var token = ""
            while let char = current, !char.isWhitespace, char != ",", char != "]", char != "}", char != "#" {
                token.append(char)
                position += 1
            }
            let cleaned = token.replacingOccurrences(of: "_", with: "")
            if let intValue = Int(cleaned) { return .int(intValue) }
            if let doubleValue = Double(cleaned) { return .double(doubleValue) }
            return .string(token)
        }
    }
}
