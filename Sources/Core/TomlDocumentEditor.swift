import Foundation

/// Serializes Swift values as TOML literals for `TomlDocumentEditor`.
enum TomlFormat {
    static func string(_ value: String) -> String {
        var output = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    output += String(format: "\\u%04X", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output + "\""
    }

    static func stringArray(_ items: [String]) -> String {
        "[" + items.map(string).joined(separator: ", ") + "]"
    }

    /// `"a, b"`, `["a"]` and `a b` style input → clean list (deduplicated, order kept).
    static func parseList(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text
            .replacingOccurrences(of: "[", with: " ")
            .replacingOccurrences(of: "]", with: " ")
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "'", with: "")
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// Line-oriented TOML editor. The document is kept as an array of lines and
/// only the lines a change touches are rewritten, so comments, key order and
/// keys the UI does not model survive an edit byte-for-byte.
struct TomlDocumentEditor {
    enum BlockKind {
        case root, table, arrayElement
    }

    struct KeySpan {
        var startLine: Int
        var endLine: Int
        var valueStartCol: Int
        var valueEndCol: Int
    }

    struct Block: Identifiable {
        /// Deterministic: `<dotted path>#<ordinal among blocks with the same path>` (root is `#0`),
        /// so two editors over the same text address blocks by the same id.
        var id: String
        var kind: BlockKind
        var path: [String]
        var startLine: Int
        var endLine: Int
        var keys: [String: KeySpan]
        var keyOrder: [String]
        var lastKeyLine: Int?

        var isRoot: Bool { kind == .root }
    }

    private(set) var lines: [String]
    private(set) var blocks: [Block] = []
    /// Blocks removed with `removeBlock`; their lines are dropped when serializing
    /// so that the other blocks keep stable ids and line numbers during a build pass.
    private var deletedIDs: Set<String> = []
    private let usesCRLF: Bool
    private let hadTrailingNewline: Bool

    var text: String {
        let separator = usesCRLF ? "\r\n" : "\n"
        let body = visibleLines.joined(separator: separator)
        return hadTrailingNewline ? body + separator : body
    }

    var root: Block { blocks.first! }

    private var visibleLines: [String] {
        guard !deletedIDs.isEmpty else { return lines }
        var dropped = [Bool](repeating: false, count: lines.count)
        for block in blocks where deletedIDs.contains(block.id) {
            for index in block.startLine..<block.endLine where index < dropped.count { dropped[index] = true }
        }
        var kept = lines.enumerated().filter { !dropped[$0.offset] }.map(\.element)
        while let last = kept.last, last.trimmingCharacters(in: .whitespaces).isEmpty { kept.removeLast() }
        return kept
    }

    init(text: String) {
        usesCRLF = text.contains("\r\n")
        let normalized = usesCRLF ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        hadTrailingNewline = normalized.hasSuffix("\n")
        var parts = normalized.components(separatedBy: "\n")
        if hadTrailingNewline, !parts.isEmpty { parts.removeLast() }
        lines = parts
        scan()
    }

    // MARK: - Lookups

    func block(id: String) -> Block? {
        guard !deletedIDs.contains(id) else { return nil }
        return blocks.first { $0.id == id }
    }

    func blocks(path: [String]) -> [Block] {
        blocks.filter { $0.path == path && !deletedIDs.contains($0.id) }
    }

    var deletedBlockIDs: Set<String> { deletedIDs }

    func rawValue(blockID: String, key: String) -> String? {
        guard let block = block(id: blockID), let span = block.keys[key] else { return nil }
        let start = Array(lines[span.startLine])
        if span.endLine > span.startLine {
            return String(start[span.valueStartCol...]) + " …"
        }
        return String(start[span.valueStartCol..<span.valueEndCol])
    }

    // MARK: - Mutations

    /// Sets `key` in the given block; a missing key is appended after the block's last key.
    mutating func set(blockID: String, key: String, value: String) {
        guard let index = blocks.firstIndex(where: { $0.id == blockID }) else { return }
        let block = blocks[index]
        if let span = block.keys[key] {
            let prefix = String(Array(lines[span.startLine])[..<span.valueStartCol])
            if span.endLine > span.startLine {
                // A multi-line value is replaced by the new single-line value;
                // a comment after the closing bracket is not carried over.
                lines[span.startLine] = prefix + value
                lines.removeSubrange((span.startLine + 1)...span.endLine)
            } else {
                let tail = String(Array(lines[span.startLine])[span.valueEndCol...])
                lines[span.startLine] = prefix + value + tail
            }
        } else {
            var insertAt: Int
            if let last = block.lastKeyLine {
                insertAt = last + 1
            } else if !block.isRoot {
                insertAt = block.startLine + 1
            } else {
                insertAt = block.endLine
                while insertAt > 0, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                    insertAt -= 1
                }
            }
            lines.insert("\(key) = \(value)", at: insertAt)
        }
        scan()
    }

    mutating func remove(blockID: String, key: String) {
        guard let block = block(id: blockID), let span = block.keys[key] else { return }
        lines.removeSubrange(span.startLine...span.endLine)
        if span.startLine < lines.count, span.startLine > 0,
           lines[span.startLine].trimmingCharacters(in: .whitespaces).isEmpty,
           lines[span.startLine - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            lines.remove(at: span.startLine)
        }
        scan()
    }

    /// Writes a dotted key such as `auth.token`, wherever it already lives:
    /// as a dotted key in the root block, or as `token` inside a `[auth]` table.
    mutating func setKey(path: [String], value: String) {
        let remainder = remainderForExisting(path)
        set(blockID: remainder.block, key: remainder.key.joined(separator: "."), value: value)
    }

    mutating func removeKey(path: [String]) {
        let remainder = remainderForExisting(path)
        remove(blockID: remainder.block, key: remainder.key.joined(separator: "."))
    }

    /// Returns the block to write into and the key path relative to that block.
    private func remainderForExisting(_ path: [String]) -> (block: String, key: [String]) {
        for block in blocks where path.starts(with: block.path) && block.path.count < path.count {
            let remainder = Array(path.dropFirst(block.path.count))
            if block.keys[remainder.joined(separator: ".")] != nil {
                return (block.id, remainder)
            }
        }
        let candidates = blocks.filter { path.starts(with: $0.path) && $0.path.count < path.count }
        let deepest = candidates.max { $0.path.count < $1.path.count } ?? root
        return (deepest.id, Array(path.dropFirst(deepest.path.count)))
    }

    mutating func appendTable(path: [String], arrayElement: Bool, entries: [(key: String, value: String)]) {
        let header = path.joined(separator: ".")
        var block = [arrayElement ? "[[\(header)]]" : "[\(header)]"]
        for entry in entries {
            block.append("\(entry.key) = \(entry.value)")
        }
        // New array elements go right after the last element of the same table
        // so trailing comments or other tables keep their place at the end.
        if let sibling = blocks(path: path).last {
            let position = (sibling.lastKeyLine ?? sibling.startLine) + 1
            lines.insert(contentsOf: [""] + block, at: position)
        } else {
            if let last = lines.last, !last.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.append("")
            }
            lines.append(contentsOf: block)
        }
        scan()
    }

    mutating func removeBlock(id: String) {
        guard let block = block(id: id), !block.isRoot else { return }
        deletedIDs.insert(id)
    }

    /// Undoes a `removeBlock` (used when a draft is restored).
    mutating func restoreBlock(id: String) {
        deletedIDs.remove(id)
    }

    // MARK: - Scanning

    private mutating func scan() {
        var scanned = [Block(id: "#0", kind: .root, path: [], startLine: 0, endLine: lines.count, keys: [:], keyOrder: [], lastKeyLine: nil)]
        var ordinals: [String: Int] = [:]
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                index += 1
                continue
            }

            let end = Self.logicalLineEnd(lines, startingAt: index)
            if trimmed.hasPrefix("[") {
                let isArray = trimmed.hasPrefix("[[")
                let inner = isArray ? trimmed.dropFirst(2) : trimmed.dropFirst()
                let closing = isArray ? inner.range(of: "]]")?.lowerBound : inner.firstIndex(of: "]")
                let header = closing.map { String(inner[..<$0]) } ?? String(inner)
                let path = Self.splitKeyPath(header)
                let pathKey = path.joined(separator: ".")
                let ordinal = ordinals[pathKey, default: 0]
                ordinals[pathKey] = ordinal + 1
                scanned[scanned.count - 1].endLine = index
                scanned.append(
                    Block(
                        id: "\(pathKey)#\(ordinal)",
                        kind: isArray ? .arrayElement : .table,
                        path: path,
                        startLine: index,
                        endLine: lines.count,
                        keys: [:],
                        keyOrder: [],
                        lastKeyLine: nil
                    )
                )
            } else if let equals = Self.firstUnquotedEquals(Array(line)) {
                let chars = Array(line)
                let key = Self.normalizeKey(String(chars[..<equals]))
                var valueStart = equals + 1
                while valueStart < chars.count, chars[valueStart].isWhitespace { valueStart += 1 }
                let span = Self.valueSpan(chars, start: valueStart, line: index, endLine: end)
                let current = scanned.count - 1
                if scanned[current].keys[key] == nil { scanned[current].keyOrder.append(key) }
                scanned[current].keys[key] = span
                scanned[current].lastKeyLine = end
            }
            index = end + 1
        }

        blocks = scanned
        deletedIDs = deletedIDs.filter { id in blocks.contains { $0.id == id } }
    }

    /// Index of the last physical line of the logical line starting at `start`
    /// (multi-line strings, arrays and inline tables continue until closed).
    static func logicalLineEnd(_ lines: [String], startingAt start: Int) -> Int {
        enum State { case code, basic, basicMulti, literal, literalMulti }
        var state = State.code
        var depth = 0
        var escaped = false

        for (lineIndex, line) in lines[start...].enumerated() {
            let chars = Array(line)
            var index = 0
            while index < chars.count {
                let char = chars[index]
                switch state {
                case .basic:
                    if escaped {
                        escaped = false
                    } else if char == "\\" {
                        escaped = true
                    } else if char == "\"" {
                        state = .code
                    }
                case .basicMulti:
                    if escaped {
                        escaped = false
                    } else if char == "\\" {
                        escaped = true
                    } else if char == "\"", index + 2 < chars.count, chars[index + 1] == "\"", chars[index + 2] == "\"" {
                        state = .code
                        index += 2
                    }
                case .literal:
                    if char == "'" { state = .code }
                case .literalMulti:
                    if char == "'", index + 2 < chars.count, chars[index + 1] == "'", chars[index + 2] == "'" {
                        state = .code
                        index += 2
                    }
                case .code:
                    switch char {
                    case "#":
                        index = chars.count
                        continue
                    case "\"":
                        if index + 2 < chars.count, chars[index + 1] == "\"", chars[index + 2] == "\"" {
                            state = .basicMulti
                            index += 2
                        } else {
                            state = .basic
                        }
                    case "'":
                        if index + 2 < chars.count, chars[index + 1] == "'", chars[index + 2] == "'" {
                            state = .literalMulti
                            index += 2
                        } else {
                            state = .literal
                        }
                    case "[", "{":
                        depth += 1
                    case "]", "}":
                        depth = max(0, depth - 1)
                    default:
                        break
                    }
                }
                index += 1
            }
            if state == .basic { state = .code }
            if state == .code && depth == 0 {
                return start + lineIndex
            }
        }
        return lines.count - 1
    }

    /// Value span for a key on line `line`; `endLine` is the logical line's last line
    /// (values that continue past the first line are replaced as a whole).
    private static func valueSpan(_ chars: [Character], start: Int, line: Int, endLine: Int) -> KeySpan {
        guard start < chars.count else {
            return KeySpan(startLine: line, endLine: line, valueStartCol: start, valueEndCol: start)
        }
        let end: Int?
        switch chars[start] {
        case "\"", "'":
            end = scanString(chars, start)
        case "[", "{":
            end = scanBracketed(chars, start)
        default:
            var index = start
            while index < chars.count, !chars[index].isWhitespace, chars[index] != "#" { index += 1 }
            end = index
        }
        if let end {
            return KeySpan(startLine: line, endLine: line, valueStartCol: start, valueEndCol: end)
        }
        return KeySpan(startLine: line, endLine: endLine, valueStartCol: start, valueEndCol: 0)
    }

    /// End index (exclusive) of a string starting at `start`, or nil when it continues on later lines.
    private static func scanString(_ chars: [Character], _ start: Int) -> Int? {
        let quote = chars[start]
        let multi = start + 2 < chars.count && chars[start + 1] == quote && chars[start + 2] == quote
        var index = start + (multi ? 3 : 1)
        var escaped = false
        while index < chars.count {
            let char = chars[index]
            if quote == "\"" {
                if escaped {
                    escaped = false
                    index += 1
                    continue
                }
                if char == "\\" {
                    escaped = true
                    index += 1
                    continue
                }
            }
            if char == quote {
                if !multi { return index + 1 }
                if index + 2 < chars.count, chars[index + 1] == quote, chars[index + 2] == quote { return index + 3 }
            }
            index += 1
        }
        return nil
    }

    /// End index (exclusive) of an array / inline table starting at `start`, or nil when it continues on later lines.
    private static func scanBracketed(_ chars: [Character], _ start: Int) -> Int? {
        var depth = 0
        var quote: Character?
        var escaped = false
        var index = start
        while index < chars.count {
            let char = chars[index]
            if let active = quote {
                if active == "\"" && escaped {
                    escaped = false
                } else if active == "\"" && char == "\\" {
                    escaped = true
                } else if char == active {
                    quote = nil
                }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "[" || char == "{" {
                depth += 1
            } else if char == "]" || char == "}" {
                depth -= 1
                if depth == 0 { return index + 1 }
            } else if char == "#" {
                break
            }
            index += 1
        }
        return nil
    }

    // MARK: - Key helpers

    static func normalizeKey(_ text: String) -> String {
        text.components(separatedBy: ".")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: ".")
    }

    static func splitKeyPath(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        for char in text {
            if let active = quote {
                if char == active {
                    quote = nil
                } else {
                    current.append(char)
                }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "." {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(char)
            }
        }
        parts.append(current.trimmingCharacters(in: .whitespaces))
        return parts.filter { !$0.isEmpty }
    }

    static func firstUnquotedEquals(_ chars: [Character]) -> Int? {
        var quote: Character?
        var escaped = false
        for (index, char) in chars.enumerated() {
            if let active = quote {
                if active == "\"" && escaped {
                    escaped = false
                } else if active == "\"" && char == "\\" {
                    escaped = true
                } else if char == active {
                    quote = nil
                }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "#" {
                return nil
            } else if char == "=" {
                return index
            }
        }
        return nil
    }
}
