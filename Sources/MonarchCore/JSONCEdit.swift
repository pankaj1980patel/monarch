import Foundation

/// Edits config.jsonc as text, so a change touches only its own entry: the user's comments,
/// layout, and values Monarch doesn't understand (any shape) stay exactly as they are.
public enum JSONCEdit {
    struct Member {
        let key: String
        let lineStart: Int
        let keyStart: Int
        let valueStart: Int
        let valueEnd: Int
        /// Just after the comma that follows the value, if there is one.
        let commaEnd: Int?
    }

    struct Object {
        let open: Int
        let close: Int
        let members: [Member]
    }

    /// Sets `value` at `path`: a top-level key, or a key inside a top-level object (such as
    /// ["bindings", "snap.left"]). Nil removes the entry. A key that isn't there takes the place
    /// of its commented line (`// "key": …,`) if there is one, else goes at the end of its object.
    /// Nil when the text can't be edited safely: not one { } object, or a parent that isn't one.
    public static func set(_ path: [String], to value: Any?, in text: String) -> String? {
        var c = Array(text)
        guard let key = path.last, var obj = topObject(c) else { return nil }
        for k in path.dropLast() {
            guard let m = obj.members.last(where: { $0.key == k }), c[m.valueStart] == "{",
                  let inner = object(c, at: m.valueStart) else { return nil }
            obj = inner
        }
        if let m = obj.members.last(where: { $0.key == key }) {
            if let value {
                c.replaceSubrange(m.valueStart..<m.valueEnd, with: Array(ConfigTemplate.json(value)))
            } else {
                c.replaceSubrange(removalRange(c, m), with: [])
            }
            return String(c)
        }
        guard let value else { return text }                       // nothing to remove
        let entry = ConfigTemplate.json(key) + ": " + ConfigTemplate.json(value)
        if let line = commentedLine(c, obj, key: key) {
            // Comma after it only if an active entry follows; the one before needs one now.
            let comma = obj.members.contains { $0.keyStart > line.end } ? "," : ""
            c.replaceSubrange(line.start..<line.end, with: Array(line.indent + entry + comma + line.note))
            if let prev = obj.members.last(where: { $0.valueEnd <= line.start }), prev.commaEnd == nil {
                c.insert(",", at: prev.valueEnd)
            }
            return String(c)
        }
        // At the end of the object, indented like its last entry.
        if let last = obj.members.last {
            let indent = String(c[last.lineStart..<last.keyStart].prefix { $0 == " " || $0 == "\t" })
            let at = last.commaEnd ?? last.valueEnd
            c.insert(contentsOf: Array((last.commaEnd == nil ? "," : "") + "\n" + indent + entry), at: at)
        } else {
            let indent = String(c[lineStart(c, obj.close)..<obj.close].prefix { $0 == " " || $0 == "\t" }) + "  "
            c.insert(contentsOf: Array("\n" + indent + entry), at: obj.open + 1)
        }
        return String(c)
    }

    // MARK: Scanning

    static func topObject(_ c: [Character]) -> Object? {
        let i = skipSpace(c, 0)
        guard i < c.count, c[i] == "{", let o = object(c, at: i) else { return nil }
        return skipSpace(c, o.close + 1) == c.count ? o : nil       // nothing after it but comments
    }

    /// The members of the object whose `{` is at `open`.
    static func object(_ c: [Character], at open: Int) -> Object? {
        var members: [Member] = []
        var i = open + 1
        while true {
            i = skipSpace(c, i)
            guard i < c.count else { return nil }
            if c[i] == "}" { return Object(open: open, close: i, members: members) }
            let keyStart = i
            let key: String
            if c[i] == "\"" || c[i] == "'" {
                guard let end = skipString(c, i) else { return nil }
                key = unquote(String(c[i..<end]))
                i = end
            } else {
                while i < c.count, c[i].isLetter || c[i].isNumber || c[i] == "_" || c[i] == "$" { i += 1 }
                guard i > keyStart else { return nil }
                key = String(c[keyStart..<i])
            }
            i = skipSpace(c, i)
            guard i < c.count, c[i] == ":" else { return nil }
            let valueStart = skipSpace(c, i + 1)
            guard let valueEnd = skipValue(c, valueStart) else { return nil }
            i = skipSpace(c, valueEnd)
            var commaEnd: Int?
            if i < c.count, c[i] == "," { commaEnd = i + 1; i += 1 }
            members.append(Member(key: key, lineStart: lineStart(c, keyStart), keyStart: keyStart,
                                  valueStart: valueStart, valueEnd: valueEnd, commaEnd: commaEnd))
        }
    }

    /// Past whitespace and // or /* */ comments.
    static func skipSpace(_ c: [Character], _ from: Int) -> Int {
        var i = from
        while i < c.count {
            if c[i].isWhitespace { i += 1; continue }
            if c[i] == "/", i + 1 < c.count, c[i + 1] == "/" {
                while i < c.count, !c[i].isNewline { i += 1 }
                continue
            }
            if c[i] == "/", i + 1 < c.count, c[i + 1] == "*" {
                i += 2
                while i + 1 < c.count, !(c[i] == "*" && c[i + 1] == "/") { i += 1 }
                i = min(c.count, i + 2)
                continue
            }
            break
        }
        return i
    }

    static func skipString(_ c: [Character], _ from: Int) -> Int? {
        let q = c[from]
        var i = from + 1
        while i < c.count {
            if c[i] == "\\" { i += 2; continue }
            if c[i] == q { return i + 1 }
            i += 1
        }
        return nil
    }

    /// Just past the value starting at `from` (a string, an object or array, or a bare word / number).
    static func skipValue(_ c: [Character], _ from: Int) -> Int? {
        guard from < c.count else { return nil }
        if c[from] == "\"" || c[from] == "'" { return skipString(c, from) }
        if c[from] == "{" || c[from] == "[" {
            var depth = 0, i = from
            while i < c.count {
                let ch = c[i]
                if ch == "\"" || ch == "'" { guard let e = skipString(c, i) else { return nil }; i = e; continue }
                if ch == "/", i + 1 < c.count, c[i + 1] == "/" || c[i + 1] == "*" { i = skipSpace(c, i); continue }
                if ch == "{" || ch == "[" { depth += 1 }
                if ch == "}" || ch == "]" { depth -= 1; if depth == 0 { return i + 1 } }
                i += 1
            }
            return nil
        }
        var i = from
        while i < c.count, !",}]".contains(c[i]), !c[i].isWhitespace,
              !(c[i] == "/" && i + 1 < c.count && (c[i + 1] == "/" || c[i + 1] == "*")) { i += 1 }
        return i > from ? i : nil
    }

    static func lineStart(_ c: [Character], _ i: Int) -> Int {
        var j = i
        while j > 0, !c[j - 1].isNewline { j -= 1 }
        return j
    }

    private static func unquote(_ s: String) -> String {
        let inner = String(s.dropFirst().dropLast())
        guard inner.contains("\\"), let d = ("\"" + inner + "\"").data(using: .utf8),
              let v = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) as? String else { return inner }
        return v
    }

    // MARK: Editing

    /// A removed entry takes its whole line with it when nothing else is on it (its comment
    /// note included).
    private static func removalRange(_ c: [Character], _ m: Member) -> Range<Int> {
        let ownLine = c[m.lineStart..<m.keyStart].allSatisfy { $0 == " " || $0 == "\t" }
        var end = m.commaEnd ?? m.valueEnd
        var j = end
        while j < c.count, c[j] == " " || c[j] == "\t" { j += 1 }
        if j + 1 < c.count, c[j] == "/", c[j + 1] == "/" { while j < c.count, !c[j].isNewline { j += 1 } }
        if ownLine, j < c.count, c[j].isNewline { end = j + 1 }
        return (ownLine ? m.lineStart : m.keyStart)..<end
    }

    /// The line `// "key": value,   // note` directly in `obj` (not inside one of its values).
    private static func commentedLine(_ c: [Character], _ obj: Object, key: String)
        -> (start: Int, end: Int, indent: String, note: String)? {
        var i = obj.open + 1
        while i < obj.close {
            let start = i
            var end = i
            while end < obj.close, !c[end].isNewline { end += 1 }
            defer { i = end + 1 }
            guard !obj.members.contains(where: { $0.valueStart < start && start < $0.valueEnd }) else { continue }
            let line = Array(c[start..<end])
            var j = 0
            while j < line.count, line[j] == " " || line[j] == "\t" { j += 1 }
            let indent = String(line[..<j])
            guard j + 1 < line.count, line[j] == "/", line[j + 1] == "/" else { continue }
            j += 2
            while j < line.count, line[j] == " " { j += 1 }
            guard j < line.count, line[j] == "\"" || line[j] == "'", let kEnd = skipString(line, j),
                  unquote(String(line[j..<kEnd])) == key else { continue }
            var k = kEnd
            while k < line.count, line[k] == " " { k += 1 }
            guard k < line.count, line[k] == ":" else { continue }
            k += 1
            while k < line.count, line[k] == " " { k += 1 }
            guard let vEnd = skipValue(line, k) else { continue }
            var rest = vEnd
            if rest < line.count, line[rest] == "," { rest += 1 }
            return (start, end, indent, String(line[rest...]))
        }
        return nil
    }
}
