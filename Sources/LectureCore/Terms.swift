import Foundation

/// AI glossary: English term → Chinese rendering (nil = keep English).
struct Glossary: Sendable {
    struct Entry: Sendable {
        let term: String
        let zh: String?
        let pattern: String
    }
    let entries: [Entry]         // longest first

    init(paths: [String]) throws {
        var text = ""
        for path in paths { text += try String(contentsOfFile: path, encoding: .utf8) + "\n" }
        var list: [Entry] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.components(separatedBy: "\t")
            guard parts.count >= 2 else { continue }
            let term = parts[0].trimmingCharacters(in: .whitespaces)
            let zh = parts[1].trimmingCharacters(in: .whitespaces)
            // Spaces/hyphens inside a term match a space, hyphen or nothing; allow plural suffix.
            var body = ""
            for ch in term {
                if ch == " " || ch == "-" { body += "[-\\s]?" } else { body += NSRegularExpression.escapedPattern(for: String(ch)) }
            }
            let pattern = "(?<![A-Za-z0-9])" + body + "(?:s|es)?(?![A-Za-z0-9])"
            if list.contains(where: { $0.term.lowercased() == term.lowercased() }) { continue }
            list.append(Entry(term: term, zh: zh == "=" ? nil : zh, pattern: pattern))
        }
        entries = list.sorted { $0.term.count > $1.term.count }
    }

    var terms: [String] { entries.map(\.term) }

    func matches(in sentence: String) -> [Entry] {
        let ns = sentence as NSString
        var covered: [NSRange] = []
        var hits: [Entry] = []
        for e in entries {
            guard let re = try? NSRegularExpression(pattern: e.pattern, options: [.caseInsensitive]) else { continue }
            for m in re.matches(in: sentence, range: NSRange(location: 0, length: ns.length)) {
                if covered.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { continue }
                covered.append(m.range)
                if !hits.contains(where: { $0.term == e.term }) { hits.append(e) }
            }
        }
        return hits
    }
}

/// Post-ASR correction table. Rules marked `hint` don't edit the text; they tell the translator "X may be Y".
struct Corrector: Sendable {
    struct Rule: Sendable { let pattern: String; let replacement: String; let hintOnly: Bool }
    let rules: [Rule]

    init(paths: [String]) throws {
        var text = ""
        for path in paths where FileManager.default.fileExists(atPath: path) { text += try String(contentsOfFile: path, encoding: .utf8) + "\n" }
        var list: [Rule] = []
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            if line.trimmingCharacters(in: .whitespaces).isEmpty || line.hasPrefix("#") { continue }
            let p = line.components(separatedBy: "\t")
            guard p.count >= 2 else { continue }
            list.append(Rule(pattern: p[0], replacement: p[1], hintOnly: p.count >= 3 && p[2].trimmingCharacters(in: .whitespaces) == "hint"))
        }
        rules = list
    }

    func apply(_ text: String) -> (text: String, hints: [String]) {
        var out = text
        var hints: [String] = []
        for r in rules {
            guard let re = try? NSRegularExpression(pattern: r.pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(out.startIndex..., in: out)
            if r.hintOnly {
                for m in re.matches(in: out, range: range) {
                    if let rr = Range(m.range, in: out) { hints.append("\"\(out[rr])\" 可能是 \(r.replacement) 的误识别") }
                }
            } else {
                out = re.stringByReplacingMatches(in: out, range: range, withTemplate: r.replacement)
            }
        }
        return (out, hints)
    }
}

/// Joins final ASR chunks and cuts them into complete sentences.
struct Segmenter {
    struct Sentence: Sendable { let text: String; let audioStart: Double; let audioEnd: Double }
    private var buffer = ""
    private var bufferStart = 0.0
    private var bufferEnd = 0.0

    mutating func add(_ text: String, audioStart: Double, audioEnd: Double) -> [Sentence] {
        let chunk = text.trimmingCharacters(in: .whitespaces)
        guard !chunk.isEmpty else { return [] }
        if buffer.isEmpty { bufferStart = audioStart }
        let base = buffer.isEmpty ? "" : buffer + " "
        let chars = Array(base + chunk)
        let chunkOffset = base.count
        bufferEnd = audioEnd
        // Estimate the audio time of a character position inside the new chunk.
        func timeAt(_ i: Int) -> Double {
            let frac = min(1, Double(max(0, i - chunkOffset)) / Double(max(1, chunk.count)))
            return audioStart + (audioEnd - audioStart) * frac
        }
        var out: [Sentence] = []
        var current = ""
        var curStart = bufferStart
        for i in 0..<chars.count {
            current.append(chars[i])
            let isEnd = ".?!".contains(chars[i]) && (i + 1 == chars.count || chars[i + 1] == " ")
            if isEnd {
                let s = current.trimmingCharacters(in: .whitespaces)
                let end = timeAt(i + 1)
                if !s.isEmpty { out.append(Sentence(text: s, audioStart: curStart, audioEnd: end)) }
                current = ""
                curStart = end
            }
        }
        buffer = current.trimmingCharacters(in: .whitespaces)
        bufferStart = curStart
        // Long run-on with no punctuation: cut it so translation doesn't stall.
        if buffer.split(separator: " ").count > 40 {
            out.append(Sentence(text: buffer, audioStart: bufferStart, audioEnd: audioEnd))
            buffer = ""
        }
        return out
    }

    /// Final text that hasn't formed a complete sentence yet.
    var pending: String { buffer }

    mutating func flush() -> Sentence? {
        defer { buffer = "" }
        return buffer.isEmpty ? nil : Sentence(text: buffer, audioStart: bufferStart, audioEnd: bufferEnd)
    }
}
