import Foundation

struct TermEntry: Identifiable, Hashable {
    let id = UUID()
    var en: String
    var zh: String                       // "=" = keep the English term as is
    var keepEnglish: Bool { zh == "=" || zh.isEmpty }
    var zhDisplay: String { keepEnglish ? "（保留英文）" : zh }
}

struct CorrectionEntry: Identifiable, Hashable {
    let id = UUID()
    var pattern: String
    var replacement: String
    var hintOnly: Bool
}

/// Glossary / correction table files under ~/Library/Application Support/LectureFloat/terms.
/// Same TSV format the recognizer reads: "english<TAB>中文" ("=" keeps English), "# …" comment lines.
enum TermsStore {
    static func glossaryURL(course: String) -> URL {
        course.isEmpty ? Paths.terms.appendingPathComponent("glossary.tsv") : Paths.courseDir.appendingPathComponent(course + ".tsv")
    }

    static func correctionsURL(course: String) -> URL {
        course.isEmpty ? Paths.terms.appendingPathComponent("corrections.tsv") : Paths.courseDir.appendingPathComponent(course + ".corrections.tsv")
    }

    /// Leading "#" lines are kept as the file header.
    static func loadGlossary(_ url: URL) -> (header: [String], entries: [TermEntry]) {
        guard let text = readText(url) else { return ([], []) }
        var header: [String] = [], entries: [TermEntry] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") { if entries.isEmpty { header.append(line) }; continue }
            let p = line.components(separatedBy: "\t")
            guard p.count >= 2 else { continue }
            entries.append(TermEntry(en: p[0].trimmingCharacters(in: .whitespaces), zh: p[1].trimmingCharacters(in: .whitespaces)))
        }
        return (header, entries)
    }

    static func saveGlossary(_ url: URL, header: [String], entries: [TermEntry]) throws {
        let body = entries.map { "\($0.en)\t\($0.keepEnglish ? "=" : $0.zh)" }
        try ((header + body).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    static func loadCorrections(_ url: URL) -> [CorrectionEntry] {
        guard let text = readText(url) else { return [] }
        return text.components(separatedBy: .newlines).compactMap { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty || line.hasPrefix("#") { return nil }
            let p = line.components(separatedBy: "\t")
            guard p.count >= 2 else { return nil }
            return CorrectionEntry(pattern: p[0], replacement: p[1], hintOnly: p.count >= 3 && p[2].trimmingCharacters(in: .whitespaces) == "hint")
        }
    }

    /// UTF-8 first, then GB18030 (CSV saved by Excel on Chinese Windows), then UTF-16. Strips a BOM.
    static func readText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: gb18030) ?? String(data: data, encoding: .utf16) else { return nil }
        return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
    }

    /// One term per line: "term<TAB>译法", "term,译法", "term，译法", "term → 译法", or just "term" (keep English).
    /// Extra columns are ignored; header rows and lines without any Latin letter are skipped.
    static func parseImport(_ text: String) -> [TermEntry] {
        let headerWords: Set<String> = ["英文", "english", "term", "terms", "术语", "word", "en"]
        let quotes = CharacterSet(charactersIn: " \t\"'“”‘’")
        var out: [TermEntry] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            var en = line, zh = ""
            for sep in ["\t", "→", "=>", ",", "，", ";", "；"] {
                if let r = line.range(of: sep) {
                    en = String(line[..<r.lowerBound])
                    zh = String(line[r.upperBound...])
                    break
                }
            }
            // keep only the second column
            zh = zh.components(separatedBy: CharacterSet(charactersIn: "\t,，;；")).first ?? ""
            en = en.trimmingCharacters(in: quotes)
            zh = zh.trimmingCharacters(in: quotes)
            guard en.range(of: "[A-Za-z]", options: .regularExpression) != nil else { continue }
            if headerWords.contains(en.lowercased()) { continue }
            out.append(TermEntry(en: en, zh: zh.isEmpty || zh == "=" ? "=" : zh))
        }
        return out
    }

    /// Merge imported terms into `entries` (case-insensitive on the English term).
    /// A new translation replaces an existing one; "keep English" never overwrites a real translation.
    static func merge(_ incoming: [TermEntry], into entries: inout [TermEntry]) -> (added: Int, updated: Int, skipped: Int) {
        var added = 0, updated = 0, skipped = 0
        for t in incoming {
            if let i = entries.firstIndex(where: { $0.en.caseInsensitiveCompare(t.en) == .orderedSame }) {
                if !t.keepEnglish && entries[i].zh != t.zh { entries[i].zh = t.zh; updated += 1 } else { skipped += 1 }
            } else {
                entries.append(t)
                added += 1
            }
        }
        return (added, updated, skipped)
    }
}
